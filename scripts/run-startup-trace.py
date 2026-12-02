#!/usr/bin/env python3
"""Run only disposable shown BrowserUI/Quick handoffs with owned random profile stores and an owned loopback fixture."""
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import threading
import urllib.request

root = Path('.build/startup-trace-native').resolve()
root.mkdir(parents=True, exist_ok=True)
source = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
tracked = subprocess.check_output(['git', 'ls-files', 'Sources', 'Resources', 'scripts', '.github/workflows/ci.yml'], text=True).splitlines()
inputs = {name: hashlib.sha256(Path(name).read_bytes()).hexdigest() for name in tracked}
sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
flags = ['-sdk', sdk, '-target', os.uname().machine + '-apple-macosx14.0',
         '-module-cache-path', str(root / 'cache'), '-warnings-as-errors', '-O']

def compile(name, args):
    with (root / (name + '-compile.log')).open('wb') as output:
        result = subprocess.run(['xcrun', 'swiftc', *flags, *args], stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        print((root / (name + '-compile.log')).read_text(), flush=True)
        raise SystemExit(result.returncode)

compile('core', ['-whole-module-optimization', '-emit-module', '-emit-library', '-module-name', 'BrowserCore',
                *map(str, sorted(Path('Sources/BrowserCore').glob('*.swift'))),
                '-o', str(root / 'libBrowserCore.dylib'), '-emit-module-path', str(root / 'BrowserCore.swiftmodule')])
app = root / 'Alcove Startup Trace QA.app'
mac = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
mac.mkdir(parents=True, exist_ok=True)
resources.mkdir(exist_ok=True)
shutil.copytree('Resources/WebsiteProtection', resources / 'WebsiteProtection', dirs_exist_ok=True)
shutil.copytree('Sources/Browser/ReaderAssets', resources / 'ReaderAssets', dirs_exist_ok=True)
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.alcove.qa.startup-trace', 'CFBundleExecutable': 'PagePaper',
    'CFBundleName': 'Alcove Startup Trace QA', 'CFBundlePackageType': 'APPL',
    'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
}))
compile('browser', ['-parse-as-library', '-I', str(root), '-L', str(root), '-lBrowserCore',
                   '-Xlinker', '-rpath', '-Xlinker', str(root),
                   *[str(p) for p in sorted(Path('Sources/Browser').glob('*.swift')) if p.name != 'main.swift'],
                   'scripts/StartupTraceNativeChecks.swift', 'scripts/StartupTrace.swift', 'scripts/OwnedWebsiteStores.swift', '-o', str(mac / 'PagePaper')])
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)

html = b'''<!doctype html><meta charset="utf-8"><title>Owned adoption document</title>
<style>html,body{margin:0;min-height:1200px;background:#18cd78;font:18px system-ui}h1,input{margin:24px}#element{position:relative;margin:24px;width:160px;height:96px;background:#2244cc;color:white}.white{position:absolute;left:25%;top:25%;width:10%;height:10%;background:white}.orange{position:absolute;left:65%;top:65%;width:10%;height:10%;background:#ff9900}</style>
<h1>Owned adoption document</h1><div id="element">Live page<div class="white"></div><div class="orange"></div></div><input id="draft" value="Initial"><script>window.paperToken=crypto.randomUUID();</script>'''
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/page':
            body, kind = html, 'text/html; charset=utf-8'
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass
    def log_message(self, *_):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
server.daemon_threads = True
worker = threading.Thread(target=server.serve_forever, daemon=True)
worker.start()
capture = root / 'capture'
timed_out = False
try:
    with (root / 'native.log').open('wb') as output:
        child = subprocess.Popen([str(mac / 'PagePaper')],
            env={**os.environ, 'ALCOVE_PAPER_OUTPUT': str(capture),
                 'ALCOVE_PAPER_FIXTURE': f'http://127.0.0.1:{server.server_port}/'},
            stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = child.wait(timeout=150)
        except subprocess.TimeoutExpired:
            timed_out = True
            child.terminate()
            try:
                code = child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                child.kill(); code = child.wait()
finally:
    server.shutdown(); server.server_close(); worker.join(timeout=5)
cleanup_code = None
cleanup_timed_out = False
with (root / 'cleanup.log').open('wb') as output:
    try:
        cleanup_code = subprocess.run([str(mac / 'PagePaper'), '--cleanup-owned-stores'], stdout=output, stderr=subprocess.STDOUT, timeout=30).returncode
    except subprocess.TimeoutExpired:
        cleanup_timed_out = True
log = (root / 'native.log').read_text(errors='replace')
print(log, flush=True)
unchanged = all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest() == digest for p, digest in inputs.items())
final_record = capture / 'quick-adoption.json'
progress_record = capture / 'quick-adoption-progress.json'
record = json.loads(final_record.read_text()) if final_record.is_file() else (json.loads(progress_record.read_text()) if progress_record.is_file() else {})
images = record.get('images', [])
images_good = bool(images) and all(hashlib.sha256((capture / item['file']).read_bytes()).hexdigest() == item['sha256'] for item in images)
passed = len(re.findall(r'^PASS:', log, re.M))
failed = re.findall(r'^FAIL:.*$', log, re.M)
good = (final_record.is_file() and record.get('completeQuickAdoptionFlow') is True and code == 0 and not timed_out and unchanged and not failed and passed == 46
        and record.get('checks') == 46 and record.get('failures') == 0 and len(images) == 6
        and record.get('ownedProcessID') == child.pid and record.get('contentScope') == 'currentProcess'
        and record.get('permissionsRequested') is False and record.get('screenRecordingStateUnchanged') is True
        and images_good and record.get('finishedCases') == ['private', 'normal-root', 'normal-secondary']
        and cleanup_code == 0 and not cleanup_timed_out)
receipt = {'source': source, 'inputs': inputs, 'inputsUnchanged': unchanged,
           'completeQuickAdoptionFlow': record.get('completeQuickAdoptionFlow') is True, 'nativeExit': code, 'nativeReaped': True, 'timedOut': timed_out, 'nativePID': child.pid,
           'passes': passed, 'failures': failed, 'expectedChecks': 46, 'images': images, 'good': good,
           'binarySHA256': hashlib.sha256((mac / 'PagePaper').read_bytes()).hexdigest(),
           'sdk': sdk, 'cleanupExit': cleanup_code, 'cleanupTimedOut': cleanup_timed_out, 'finishedCases': record.get('finishedCases', []), 'optimization': '-O', 'coreWholeModuleOptimization': True,
           'startupTrace': record.get('startupTrace', []), 'startupTraceDropped': record.get('startupTraceDropped'),
           'scope': record.get('scope', 'Native surface fixture did not complete')}
(root / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
print('QUICK_ADOPTION_QUALIFICATION', json.dumps({k: receipt[k] for k in ['good', 'nativeExit', 'passes', 'failures']}), flush=True)
sys.exit(0 if good else 1)
