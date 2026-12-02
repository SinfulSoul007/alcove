#!/usr/bin/env python3
"""Build a source-exact private-window diagnostic and reap its native process."""
from pathlib import Path
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys

root = Path('.build/appkit-motion-control').resolve()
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
app = root / 'Alcove Sidebar Motion QA.app'
mac = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
mac.mkdir(parents=True, exist_ok=True)
resources.mkdir(exist_ok=True)
shutil.copytree('Resources/WebsiteProtection', resources / 'WebsiteProtection', dirs_exist_ok=True)
shutil.copytree('Sources/Browser/ReaderAssets', resources / 'ReaderAssets', dirs_exist_ok=True)
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.alcove.qa.sidebar-motion', 'CFBundleExecutable': 'SidebarMotion',
    'CFBundleName': 'Alcove Sidebar Motion QA', 'CFBundlePackageType': 'APPL',
    'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
}))
compile('browser', ['-parse-as-library', '-I', str(root), '-L', str(root), '-lBrowserCore',
                   '-Xlinker', '-rpath', '-Xlinker', str(root),
                   *[str(p) for p in sorted(Path('Sources/Browser').glob('*.swift')) if p.name != 'main.swift'],
                   'scripts/PlainAppKitMotionChecks.swift', '-o', str(mac / 'SidebarMotion')])
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)
capture = root / 'capture'
timed_out = False
with (root / 'native.log').open('wb') as output:
    child = subprocess.Popen([str(mac / 'SidebarMotion')], env={**os.environ, 'ALCOVE_MOTION_OUTPUT': str(capture)},
                             stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        code = child.wait(timeout=90)
    except subprocess.TimeoutExpired:
        timed_out = True
        child.terminate()
        try:
            code = child.wait(timeout=10)
        except subprocess.TimeoutExpired:
            child.kill()
            code = child.wait()
log = (root / 'native.log').read_text(errors='replace')
print(log, flush=True)
unchanged = all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest() == digest for p, digest in inputs.items())
motion = json.loads((capture / 'motion.json').read_text()) if (capture / 'motion.json').is_file() else {}
images = motion.get('images', [])
images_good = bool(images) and all(hashlib.sha256((capture / record['file']).read_bytes()).hexdigest() == record['sha256'] for record in images)
passed = len(re.findall(r'^PASS:', log, re.M))
failed = re.findall(r'^FAIL:.*$', log, re.M)
marked = os.environ.get('ALCOVE_MOTION_MARKERS') == '1'
expected_checks = 40 if marked else 31
good = (code == 0 and not timed_out and unchanged and not failed and passed == expected_checks
        and motion.get('checks') == expected_checks and motion.get('failures') == 0
        and motion.get('ownedProcessID') == child.pid and motion.get('contentScope') == 'currentProcess'
        and motion.get('permissionsRequested') is False and motion.get('screenRecordingStateUnchanged') is True
        and images_good)
receipt = {'source': source, 'inputs': inputs, 'inputsUnchanged': unchanged,
           'markedDocument': marked, 'expectedChecks': expected_checks,
           'nativeExit': code, 'nativeReaped': True, 'timedOut': timed_out, 'nativePID': child.pid,
           'passes': passed, 'failures': failed, 'images': images, 'good': good,
           'binarySHA256': hashlib.sha256((mac / 'SidebarMotion').read_bytes()).hexdigest(),
           'metrics': motion.get('metrics', []), 'sdk': sdk,
           'optimization': '-O', 'coreWholeModuleOptimization': True,
           'scope': motion.get('scope', 'Native experiment did not complete')}
(root / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
print('SIDEBAR_MOTION_QUALIFICATION', json.dumps({key: receipt[key] for key in ['good', 'nativeExit', 'passes', 'failures', 'metrics']}), flush=True)
sys.exit(0 if good else 1)
