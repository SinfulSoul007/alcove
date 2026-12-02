#!/usr/bin/env python3
"""Compile and measure only a minimal, newly owned WebKit QA app on a CI Mac."""
from pathlib import Path
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from motion_axis_result import classify_motion

mode = os.environ.get('ALCOVE_MOTION_AXIS')
if mode not in ('coupled', 'translation', 'resize'):
    raise SystemExit('Unknown axis mode')
driver = os.environ.get('ALCOVE_MOTION_DRIVER')
if driver not in ('per-tick','transaction'):
    raise SystemExit('Unknown animation driver')
root = Path('.build/webkit-motion-transaction', driver, mode).resolve()
root.mkdir(parents=True, exist_ok=False)
source = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
paths = ['scripts/WKMotionAxisChecks.swift', 'scripts/run-webkit-motion-axis.py',
         'scripts/motion_axis_result.py', 'scripts/check-motion-axis-result.py', '.github/workflows/ci.yml']
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
inputs = {p: sha(p) for p in paths}
for path in paths:
    tracked = subprocess.check_output(['git', 'show', f'{source}:{path}'])
    if hashlib.sha256(tracked).hexdigest() != inputs[path]:
        raise SystemExit(f'Worktree input differs from committed source: {path}')
sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
if os.uname().machine != 'arm64':
    raise SystemExit('This control requires an ARM64 runner')
app = root/'WebKit Motion Axis QA.app'
mac = app/'Contents/MacOS'
mac.mkdir(parents=True)
info = app/'Contents/Info.plist'
info.write_bytes(plistlib.dumps(dict(
    CFBundleIdentifier='dev.alcove.qa.webkit-motion-axis', CFBundleExecutable='WKMotionAxis',
    CFBundleName='WebKit Motion Axis QA', CFBundlePackageType='APPL', CFBundleVersion='1',
    NSPrincipalClass='NSApplication', NSHighResolutionCapable=True, LSMinimumSystemVersion='14.0')))
command = ['xcrun', 'swiftc', '-parse-as-library', '-O', '-warnings-as-errors',
           '-sdk', sdk, '-target', 'arm64-apple-macosx14.0', '-module-cache-path', str(root/'cache'),
           'scripts/WKMotionAxisChecks.swift', '-o', str(mac/'WKMotionAxis')]
with (root/'compile.log').open('wb') as log:
    result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=180)
if result.returncode:
    print((root/'compile.log').read_text(), flush=True)
    raise SystemExit(result.returncode)
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True, capture_output=True)
signature = subprocess.run(['codesign', '--verify', '--strict', '--verbose=2', str(app)],
                           capture_output=True, text=True)
if signature.returncode:
    raise SystemExit(signature.stdout+signature.stderr)
signature_info = subprocess.run(['codesign','-d','--verbose=4',str(app)],capture_output=True,text=True,check=True)
capture = root/'capture'
env = {**os.environ, 'ALCOVE_MOTION_MARKERS':'1', 'ALCOVE_MOTION_GEOMETRY':'off',
       'ALCOVE_MOTION_OUTPUT':str(capture)}
timed_out = False
with (root/'native.log').open('wb') as log:
    child = subprocess.Popen([str(mac/'WKMotionAxis')], env=env, stdout=log,
                             stderr=subprocess.STDOUT, start_new_session=True)
    try:
        code = child.wait(timeout=90)
    except subprocess.TimeoutExpired:
        timed_out = True
        child.terminate()
        try:
            code = child.wait(timeout=10)
        except subprocess.TimeoutExpired:
            child.kill()
            code = child.wait(timeout=10)
log = (root/'native.log').read_text(errors='replace')
print(log, flush=True)
motion = json.loads((capture/'motion.json').read_text()) if (capture/'motion.json').exists() else {}
images = motion.get('images', [])
images_good = (bool(images) and motion.get('allRecordedFramesRetained') is True and
    len(images) == motion.get('retainedStreamFrames', -2) + 1 and all(
    Path(item['file']).name == item['file'] and sha(capture/item['file']) == item['sha256']
    for item in images))
unchanged = all(sha(p) == h for p,h in inputs.items())
passed = len(re.findall(r'^PASS:', log, re.M))
failed = re.findall(r'^FAIL:.*$', log, re.M)
provenance_valid = (motion.get('mode') == mode and motion.get('driver') == driver and
             motion.get('curve') == 'linear' and motion.get('duration') == .28 and motion.get('ownedProcessID') == child.pid and
             motion.get('contentScope') == 'currentProcess' and images_good and unchanged and
             motion.get('permissionsRequested') is False and motion.get('screenRecordingStateUnchanged') is True)
classification = classify_motion(code, timed_out, passed, failed, motion, provenance_valid)
completed = classification != 'invalid'
good = classification == 'aligned'
receipt = dict(source=source, inputs=inputs, inputsUnchanged=unchanged, mode=mode, driver=driver,
               command=command, sdk=sdk, nativePID=child.pid, nativeExit=code,
               nativeReaped=True, timedOut=timed_out, checks=passed+len(failed),
               passes=passed, failures=failed, measurementCompleted=completed,
               classification=classification, allPixelChecksPassed=good, productionQualified=False,
               images=images, imagesAuthenticated=images_good, metrics=motion.get('metrics', []),
               binarySHA256=sha(mac/'WKMotionAxis'), infoSHA256=sha(info), signatureVerificationExit=signature.returncode,
               signatureInfo=signature_info.stdout+signature_info.stderr,
               webkitVersion=motion.get('webkitVersion'), scope=motion.get('scope'))
(root/'receipt.json').write_text(json.dumps(receipt, indent=2)+'\n')
print('WEBKIT_AXIS_DIAGNOSTIC', json.dumps({k:receipt[k] for k in (
    'mode','driver','measurementCompleted','allPixelChecksPassed','nativeExit','passes','failures','webkitVersion')}), flush=True)
sys.exit(0 if good else 1)
