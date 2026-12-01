#!/usr/bin/env python3
"""Run only disposable private BrowserUI windows and an owned loopback fixture."""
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

root = Path('.build/quick-peek-paint').resolve()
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
app = root / 'Alcove Quick Peek QA.app'
mac = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
mac.mkdir(parents=True, exist_ok=True)
resources.mkdir(exist_ok=True)
shutil.copytree('Resources/WebsiteProtection', resources / 'WebsiteProtection', dirs_exist_ok=True)
shutil.copytree('Sources/Browser/ReaderAssets', resources / 'ReaderAssets', dirs_exist_ok=True)
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.alcove.qa.quick-peek', 'CFBundleExecutable': 'PagePaper',
    'CFBundleName': 'Alcove Quick Peek QA', 'CFBundlePackageType': 'APPL',
    'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
}))
compile('browser', ['-parse-as-library', '-I', str(root), '-L', str(root), '-lBrowserCore',
                   '-Xlinker', '-rpath', '-Xlinker', str(root),
                   *[str(p) for p in sorted(Path('Sources/Browser').glob('*.swift')) if p.name != 'main.swift'],
                   'scripts/QuickPeekPaintChecks.swift', 'scripts/QuickPaintProbe.swift', '-o', str(mac / 'PagePaper')])
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)

video_url = 'https://raw.githubusercontent.com/WebKit/WebKit/26695efdefc6076049ec50713a2c4e54b90b4d47/LayoutTests/media/content/test-25fps.mp4'
video_sha = 'c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6'
with urllib.request.urlopen(video_url, timeout=45) as response:
    video = response.read(2_000_001)
if len(video) > 2_000_000 or hashlib.sha256(video).hexdigest() != video_sha:
    raise RuntimeError('Pinned public WebKit video failed integrity verification')
html = b'''<!doctype html><meta charset="utf-8"><title>Owned page paper</title>
<style>html,body{margin:0;min-height:1800px;background:#18cd78;font:18px system-ui}
button{margin:12px;padding:8px;font:18px system-ui}.row{display:flex;gap:24px;margin:24px;align-items:center}
#element{position:relative;width:160px;height:96px;background:#2244cc;color:white}
#element:fullscreen{width:100vw;height:100vh;margin:0;background:#2244cc}
.witness-white{position:absolute;left:25%;top:25%;width:10%;height:10%;background:white}
.witness-orange{position:absolute;left:65%;top:65%;width:10%;height:10%;background:#ff9900}
video{display:block;width:320px;height:180px;background:black;object-fit:contain}
video:fullscreen{width:100vw;height:100vh;box-sizing:border-box;padding:48px 48px 192px;margin:0;border:0;background:black;object-fit:contain;object-position:50% 50%}input{margin:24px}</style>
<button id="enter-element" data-target="element">Fullscreen blue panel</button>
<button id="enter-video" data-target="video">Fullscreen paused video</button>
<div class="row"><div id="element">Owned blue panel<div class="witness-white"></div><div class="witness-orange"></div></div>
<video id="video" src="/video.mp4" preload="auto" muted playsinline></video></div>
<input id="draft" value="Initial"><script>
window.paperToken=crypto.randomUUID();
document.addEventListener('click',e=>{window.paperLastClick={id:e.target.id,tag:e.target.tagName,trusted:e.isTrusted,active:navigator.userActivation.isActive};},true);
document.querySelectorAll('button').forEach(button=>button.addEventListener('click',e=>{
 const target=e.currentTarget.dataset.target;
 window.paperClick={trusted:e.isTrusted,active:navigator.userActivation.isActive,target};
 document.getElementById(target).requestFullscreen()
  .then(()=>window.paperFullscreenResult='entered')
  .catch(e=>window.paperFullscreenResult=e.name+': '+e.message);
}));</script>'''
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/page':
            body, kind = html, 'text/html; charset=utf-8'
        elif self.path == '/video.mp4':
            body, kind = video, 'video/mp4'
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
log = (root / 'native.log').read_text(errors='replace')
print(log, flush=True)
unchanged = all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest() == digest for p, digest in inputs.items())
final_record = capture / 'quick-peek.json'
progress_record = capture / 'quick-peek-progress.json'
record = json.loads(final_record.read_text()) if final_record.is_file() else (json.loads(progress_record.read_text()) if progress_record.is_file() else {})
images = record.get('images', [])
images_good = bool(images) and all(hashlib.sha256((capture / item['file']).read_bytes()).hexdigest() == item['sha256'] for item in images)
passed = len(re.findall(r'^PASS:', log, re.M))
failed = re.findall(r'^FAIL:.*$', log, re.M)
good = (final_record.is_file() and record.get('completeQuickPeekFlow') is True and code == 0 and not timed_out and unchanged and not failed and passed == 21
        and record.get('checks') == 21 and record.get('failures') == 0 and len(images) == 5
        and record.get('ownedProcessID') == child.pid and record.get('contentScope') == 'currentProcess'
        and record.get('permissionsRequested') is False and record.get('screenRecordingStateUnchanged') is True
        and images_good and record.get('staleBorrowedUpdates', 0) > 0 and record.get('exitKVOUpdates', 0) > 0)
receipt = {'source': source, 'inputs': inputs, 'inputsUnchanged': unchanged,
           'completeQuickPeekFlow': record.get('completeQuickPeekFlow') is True, 'nativeExit': code, 'nativeReaped': True, 'timedOut': timed_out, 'nativePID': child.pid,
           'passes': passed, 'failures': failed, 'expectedChecks': 21, 'images': images, 'good': good,
           'staleBorrowedUpdates': record.get('staleBorrowedUpdates', 0),
           'manualStaleUpdates': record.get('manualStaleUpdates', 0), 'borrowedKVOUpdates': record.get('borrowedKVOUpdates', 0),
           'exitKVOUpdates': record.get('exitKVOUpdates', 0), 'kvoReplayStates': record.get('kvoReplayStates', []),
           'binarySHA256': hashlib.sha256((mac / 'PagePaper').read_bytes()).hexdigest(),
           'sdk': sdk, 'videoSHA256': video_sha, 'optimization': '-O', 'coreWholeModuleOptimization': True,
           'scope': record.get('scope', 'Native surface fixture did not complete')}
(root / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
print('QUICK_PEEK_QUALIFICATION', json.dumps({k: receipt[k] for k in ['good', 'nativeExit', 'passes', 'failures']}), flush=True)
sys.exit(0 if good else 1)
