"""Bounded hosted-only minimal WKWebView reference; never launches Alcove."""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import time
from urllib.request import urlopen

from run_installed_pointer import finish


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--helper', type=Path, required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--evidence', type=Path, required=True)
    parser.add_argument('--variant', choices=['plain-space', 'media-space'], required=True)
    args = parser.parse_args()
    if os.environ.get('GITHUB_ACTIONS') != 'true': parser.error('Disposable hosted Mac only')
    build = (Path.cwd()/'.build').resolve()
    helper, app, root = args.helper.resolve(), args.app.resolve(), args.evidence.resolve()
    if any(not p.is_relative_to(build) for p in [helper, app, root]) or app.name != 'WKReference.app':
        parser.error('Require separately owned build paths')
    if root.exists() or root.is_symlink(): parser.error('Require fresh reference evidence')
    root.mkdir(parents=True, mode=0o700)
    executable = app/'Contents/MacOS/WKReference'
    sources = Path(__file__).resolve().parent
    paths = [helper, executable, app/'Contents/Info.plist', Path(__file__).resolve(),
        *[sources/name for name in ['ReferenceWKApp.swift', 'ReferenceWKController.swift', 'owned_fullscreen_site.py',
            'InstalledAlcoveBrowserChecks.swift', 'InstalledFullscreenPointerChecks.swift', 'run_installed_pointer.py']],
        build/'ReferenceBrowserUtilities.swift', build/'ReferencePointerUtilities.swift']
    libproc = ctypes.CDLL('/usr/lib/libproc.dylib')
    libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    libproc.proc_pidpath.restype = ctypes.c_int

    def owned(pid):
        data = ctypes.create_string_buffer(4096)
        if libproc.proc_pidpath(pid, data, len(data)) <= 0: return False
        try: return os.path.samefile(data.value.decode(), executable)
        except OSError: return False

    def pids():
        return [int(p) for p in subprocess.check_output(['ps', '-axo', 'pid='], text=True, timeout=5).split() if owned(int(p))]

    if pids(): parser.error('A reference app process already exists')
    media_args = []
    if args.variant == 'media-space':
        with urlopen('https://raw.githubusercontent.com/WebKit/WebKit/26695efdefc6076049ec50713a2c4e54b90b4d47/LayoutTests/media/content/test-25fps.mp4', timeout=45) as response:
            video = response.read(2_000_001)
        if not 0 < len(video) <= 2_000_000 or hashlib.sha256(video).hexdigest() != 'c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6':
            raise ValueError('Pinned media mismatch')
        media = root/'pinned-control-video.mp4'; media.write_bytes(video); paths.append(media)
        media_args = ['--video', str(media)]
    inputs = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    info = plistlib.loads(Path('/System/Library/Frameworks/WebKit.framework/Resources/Info.plist').read_bytes())
    signature = subprocess.run(['codesign', '-dv', '--verbose=4', str(app)], capture_output=True, text=True, timeout=10)
    receipt = {'variant': args.variant, 'inputs': inputs, 'systemWebKit': {k: info.get(k, '') for k in ['CFBundleShortVersionString', 'CFBundleVersion']},
        'referenceSignatureExit': signature.returncode, 'referenceSignatureDescription': signature.stdout+signature.stderr,
        'nativeExit': None, 'helperReaped': False, 'timedOut': False, 'inputsUnchanged': False,
        'cleanupClean': False, 'consumerAppLaunched': False, 'consumerSourceChanged': False, 'qualificationScope': 'framework-context-reference-only'}
    server = native = None
    env = dict(os.environ)
    env.update(ALCOVE_REFERENCE_APP=str(app), ALCOVE_REFERENCE_READY=str(root/'reference-ready.json'),
               ALCOVE_REFERENCE_EVIDENCE=str(root), ALCOVE_FULLSCREEN_VARIANT=args.variant)
    try:
        with (root/'fixture.log').open('wb') as output:
            server = subprocess.Popen([sys.executable, '-u', str(sources/'owned_fullscreen_site.py'),
                '--ready-file', env['ALCOVE_REFERENCE_READY'], '--evidence', str(root/'fixture'), '--variant', args.variant, *media_args],
                stdout=output, stderr=subprocess.STDOUT)
        deadline = time.monotonic()+10
        while not Path(env['ALCOVE_REFERENCE_READY']).exists() and time.monotonic()<deadline:
            if server.poll() is not None: raise RuntimeError('Reference fixture exited before readiness')
            time.sleep(.05)
        if not Path(env['ALCOVE_REFERENCE_READY']).is_file(): raise RuntimeError('Reference fixture readiness missing')
        with (root/'reference-native.log').open('wb') as output:
            native = subprocess.Popen([str(helper)], env=env, stdout=output, stderr=subprocess.STDOUT)
            receipt['nativeExit'], receipt['timedOut'] = finish(native, 240)
            receipt['helperReaped'] = native.poll() is not None
    except Exception as error:
        receipt['driverError'] = str(error)
    finally:
        if native is not None and native.poll() is None:
            receipt['nativeExit'], receipt['timeoutDuringCleanup'] = finish(native, 1)
            receipt['helperReaped'] = native.poll() is not None
        forced = pids(); receipt['remainingAppPIDs'] = forced
        for pid in forced:
            if owned(pid):
                try: os.kill(pid, signal.SIGTERM)
                except ProcessLookupError: pass
        deadline = time.monotonic()+5
        while pids() and time.monotonic()<deadline: time.sleep(.1)
        for pid in pids():
            if owned(pid):
                try: os.kill(pid, signal.SIGKILL)
                except ProcessLookupError: pass
        deadline = time.monotonic()+5
        while pids() and time.monotonic()<deadline: time.sleep(.1)
        if server is not None:
            if server.poll() is None: server.terminate()
            receipt['serverExit'], receipt['serverTimeoutDuringCleanup'] = finish(server, 5)
            receipt['serverReaped'] = server.poll() is not None
        receipt['inputsUnchanged'] = all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest()==h for p,h in inputs.items())
        log = (root/'reference-native.log').read_text(errors='replace') if (root/'reference-native.log').exists() else ''
        receipt['legacyForcedCleanup'] = 'OWNED_INSTALLED_CLEANUP_FORCE' in log
        receipt['cleanupClean'] = not forced and not pids() and receipt.get('serverReaped', False) and not receipt['legacyForcedCleanup']
        result_path = root/'reference-result.json'
        result = json.loads(result_path.read_text()) if result_path.is_file() else {}
        receipt['outcome'] = result.get('outcome', 'inconclusive')
        receipt['completeReferenceObservation'] = (receipt['nativeExit']==0 and not receipt['timedOut'] and receipt['helperReaped']
            and receipt['inputsUnchanged'] and receipt['cleanupClean'] and result.get('complete') is True
            and result.get('variant')==args.variant and result.get('preEntryReady') is True
            and result.get('ownedAppsTerminated') is True and result.get('consumerAppLaunched') is False
            and receipt['outcome'] in ('rejected', 'entered-returned'))
        (root/'reference-driver.json').write_text(json.dumps(receipt, indent=2)+'\n')
        print(log, flush=True)
        print('REFERENCE_DRIVER', json.dumps({k: receipt[k] for k in ['nativeExit', 'timedOut', 'inputsUnchanged', 'cleanupClean', 'outcome', 'completeReferenceObservation']}), flush=True)
    return 0 if receipt['completeReferenceObservation'] else 1


if __name__ == '__main__': sys.exit(main())
