"""Compare one generated host transaction change; never edit production inputs."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
from result import classify, runtime_allowed

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('variant', choices=['control', 'isolated'])
parser.add_argument('--compile-only', action='store_true')
args = parser.parse_args()
if not args.compile_only and not runtime_allowed(os.environ, platform.mac_ver()[0], os.uname().machine):
    raise SystemExit('Native execution requires the qualified disposable GitHub-hosted macOS26 runner; use --compile-only elsewhere.')
repo = Path(__file__).resolve().parents[2]
os.chdir(repo)
out = repo / '.build/sidebar-host-transaction' / args.variant
out.mkdir(parents=True, exist_ok=True)
generated = out / 'browser'
generated.mkdir(exist_ok=True)
fixture = Path(__file__).with_name('Checks.swift')
original = sorted(Path('Sources/Browser').glob('*.swift'))
core = sorted(Path('Sources/BrowserCore').glob('*.swift'))
tracked = subprocess.check_output(['git', 'ls-files', '-z'], text=True).split('\0')
inputs = [Path(p) for p in tracked if p and not p.startswith('.superpowers/')]
inputs += [fixture, *Path(__file__).parent.glob('*.py')]
def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()
before = {str(p.resolve().relative_to(repo)): digest(p) for p in inputs}
source = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()

def isolated_host(text):
    old = '    private func fitContent() {if let view = subviews.first,view.frame != bounds {view.frame = bounds}}'
    new = '''    // Experiment: prevent inherited host animations on child geometry.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit(); NSAnimationContext.endGrouping() }
        super.resizeSubviews(withOldSize: oldSize)
    }
    private func fitContent() {
        guard let view = subviews.first, view.frame != bounds else { return }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit(); NSAnimationContext.endGrouping() }
        view.frame = bounds
    }'''
    assert text.count(old) == 1 and text.count('import SwiftUI\n') == 1
    return text.replace('import SwiftUI\n', 'import SwiftUI\nimport QuartzCore\n').replace(old, new)

generated_inputs = {}
changed = []
consumer = []
for path in original:
    if path.name == 'main.swift': continue
    raw = path.read_bytes()
    if args.variant == 'isolated' and path.name == 'BrowserUI.swift':
        raw = isolated_host(raw.decode()).encode()
    target = generated / path.name
    target.write_bytes(raw)
    generated_inputs[str(target.relative_to(repo))] = digest(target)
    if target.read_bytes() != path.read_bytes(): changed.append(str(path))
    consumer.append(target)
assert changed == ([] if args.variant == 'control' else ['Sources/Browser/BrowserUI.swift'])
(out / 'generated-inputs.json').write_text(json.dumps(dict(variant=args.variant,
    originalSource=source, changedGeneratedSources=changed, inputs=generated_inputs), indent=2) + '\n')
sdk = os.environ.get('BROWSER_SDK') or subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
if not args.compile_only:
    sdk_version = subprocess.check_output(['xcrun', '--show-sdk-version'], text=True).strip()
    if sdk_version != '26.5' or not Path(sdk).resolve().is_relative_to(Path(os.environ['DEVELOPER_DIR']).resolve()):
        raise SystemExit('Runtime experiment requires the selected Xcode26.5 SDK.')
flags = ['-sdk', sdk, '-target', os.uname().machine + '-apple-macosx14.0',
         '-module-cache-path', str(out / 'cache'), '-warnings-as-errors', '-O']
app = out / 'Alcove Sidebar Host QA.app'
mac = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
mac.mkdir(parents=True, exist_ok=True)
resources.mkdir(exist_ok=True)
shutil.copytree('Resources/WebsiteProtection', resources / 'WebsiteProtection', dirs_exist_ok=True)
shutil.copytree('Sources/Browser/ReaderAssets', resources / 'ReaderAssets', dirs_exist_ok=True)
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.alcove.qa.sidebar-host-' + args.variant,
    'CFBundleExecutable': 'SidebarHost', 'CFBundleName': 'Alcove Sidebar Host QA',
    'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
}))
def compile(name, arguments):
    with (out / (name + '-compile.log')).open('w') as log:
        result = subprocess.run(['xcrun', 'swiftc', *flags, *arguments], stdout=log, stderr=subprocess.STDOUT)
    if result.returncode: raise RuntimeError(f'{name} compile exit {result.returncode}; see {out}')
compile('core', ['-whole-module-optimization', '-emit-module', '-emit-library', '-module-name', 'BrowserCore',
    *map(str, core), '-o', str(out / 'libBrowserCore.dylib'), '-emit-module-path', str(out / 'BrowserCore.swiftmodule')])
runtime_dependencies = {str(path.relative_to(repo)): digest(path)
    for path in [out / 'libBrowserCore.dylib', out / 'BrowserCore.swiftmodule']}
compile('browser', ['-parse-as-library', '-I', str(out), '-L', str(out), '-lBrowserCore',
    '-Xlinker', '-rpath', '-Xlinker', str(out), *map(str, consumer), str(fixture), '-o', str(mac / 'SidebarHost')])
def unchanged():
    return all((repo / p).is_file() and digest(repo / p) == sha
        for p, sha in {**before, **generated_inputs, **runtime_dependencies}.items())
assert unchanged()
if args.compile_only:
    receipt = dict(variant=args.variant, source=source, compilerExits=[0, 0],
        productionInputsUnchanged=True, generatedInputsUnchanged=True,
        generatedBrowserSources=len(consumer), generatedInputs=generated_inputs,
        originalInputs=before, runtimeDependencies=runtime_dependencies,
        changedGeneratedSources=changed, nativeExecuted=False)
    (out / 'compile-only-receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print(json.dumps({k: receipt[k] for k in ['variant','compilerExits','generatedBrowserSources','changedGeneratedSources','nativeExecuted']}))
    sys.exit(0)
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)
capture = out / 'capture'
timed_out = False
with (out / 'native.log').open('w') as log:
    child = subprocess.Popen([str(mac / 'SidebarHost')], env={**os.environ,
        'ALCOVE_MOTION_OUTPUT': str(capture), 'ALCOVE_MOTION_MARKERS': '1', 'ALCOVE_MOTION_GEOMETRY': 'off'},
        stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    try: code = child.wait(timeout=90)
    except subprocess.TimeoutExpired:
        timed_out = True; child.terminate()
        try: code = child.wait(timeout=10)
        except subprocess.TimeoutExpired: child.kill(); code = child.wait()
log = (out / 'native.log').read_text()
print(log, flush=True)
motion = json.loads((capture / 'motion.json').read_text()) if (capture / 'motion.json').is_file() else {}
images = motion.get('images', [])
passes = len(re.findall(r'^PASS:', log, re.M))
failures = re.findall(r'^FAIL:.*$', log, re.M)
frames = motion.get('frames', [])
stream_images = [i for i in images if i['phase'] in ['pinned-start', 'hiding', 'showing']]
images_good = bool(images) and all(digest(capture / i['file']) == i['sha256'] for i in images)
complete = (bool(frames) and motion.get('allRecordedFramesRetained') is True and len(frames) == len(stream_images)
            and [f['presentationTime'] for f in frames] == [i['presentationTime'] for i in stream_images])
stable = unchanged()
facts = dict(nativeExit=code, timedOut=timed_out, inputsUnchanged=stable, imagesAuthenticated=images_good,
    allMeasuredFramesRetained=complete, passes=passes, failures=failures,
    checks=motion.get('checks'), reportedFailures=motion.get('failures'),
    ownedCapture=motion.get('ownedProcessID') == child.pid and motion.get('contentScope') == 'currentProcess',
    privacyPreserved=motion.get('permissionsRequested') is False and motion.get('screenRecordingStateUnchanged') is True)
outcome = classify(facts)
good = outcome == 'pass'
receipt = dict(variant=args.variant, source=source, originalInputs=before, generatedInputs=generated_inputs,
    changedGeneratedSources=changed, inputsUnchanged=stable, runtimeDependencies=runtime_dependencies,
    compilerExits=[0, 0], nativeExit=code, outcome=outcome, classificationFacts=facts,
    nativeReaped=True, timedOut=timed_out, nativePID=child.pid, binarySHA256=digest(mac / 'SidebarHost'),
    passes=passes, failures=failures, expectedChecks=43, images=images,
    allMeasuredFramesRetained=complete, imagesAuthenticated=images_good, good=good,
    scope='Generated host experiment only; original production unchanged; not a browser/release qualification')
(out / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
print('HOST_TRANSACTION_RESULT', json.dumps({k: receipt[k] for k in ['variant','nativeExit','passes','failures','allMeasuredFramesRetained','outcome','good']}))
sys.exit(0 if good else 1)
