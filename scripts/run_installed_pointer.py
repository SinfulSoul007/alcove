"""Bounded hosted-only driver for the ordinary installed pointer probe."""
import argparse
import ctypes
import hashlib
import json
import os
import plistlib
from pathlib import Path
import re
import signal
import subprocess
import sys
import time
from urllib.request import urlopen


def classify_result(probe, setup, log, native_exit, timed_out, inputs_unchanged, cleanup_clean):
    if not inputs_unchanged:
        return 'invalid-evidence'
    if timed_out or not cleanup_clean or native_exit not in (0, 1):
        return 'incomplete'
    valid_setup = (isinstance(setup, dict) and setup.get('checks') == 33 and setup.get('failed') == 0
                   and setup.get('keyProviderInjected') is False and setup.get('appArgumentsInjected') is False
                   and setup.get('version') == '0.25.0' and setup.get('build') == '37'
                   and setup.get('bundleID') == 'dev.openbrowser.mac')
    if not valid_setup or not isinstance(probe, dict):
        return 'setup-or-input-failure'
    dispatch = probe.get('observations', {}).get('escapeDispatch', {})
    ready_escape = (probe.get('preEntryReady') is True and probe.get('nativePresenterReady') is True and probe.get('escapeRoute') in ('pid', 'hid')
                    and dispatch.get('route') == probe.get('escapeRoute')
                    and type(dispatch.get('nativePresenterID')) is int and 0 < dispatch['nativePresenterID'] <= 0xffffffff
                    and dispatch.get('foregroundGuarded') is True)
    if (native_exit == 0 and probe.get('checks') == 13 and probe.get('expectedChecks') == 13
            and probe.get('complete') is True and probe.get('phase') == 'complete'
            and ready_escape and probe.get('qualifiedFullscreenSetup') is True and probe.get('escapeReturnObserved') is True
            and probe.get('ownedAppsTerminated') is True and probe.get('controllerSetsWindowSize') is False
            and len(re.findall(r'^PASS:', log, re.M)) == 33
            and len(re.findall(r'^INPUT PASS:', log, re.M)) == 13
            and not re.search(r'^(?:INPUT )?FAIL:', log, re.M)):
        return 'qualified'
    domains = {'return-stability-timeout', 'return-state-changed-before-capture', 'return-state-changed-during-capture'}
    if (native_exit == 1 and probe.get('checks', 0) >= 10
            and ready_escape and probe.get('qualifiedFullscreenSetup') is True and probe.get('escapeReturnObserved') is True
            and probe.get('phase') in ('return-stability', 'return-capture')
            and probe.get('failureDomain') in domains):
        sample = probe.get('observations', {}).get('returnSample', {})
        if sample.get('framesAvailable') is True:
            if probe.get('returnFailureKind') == 'window-frame' and sample.get('frameMatch') is False:
                return 'window-return-failure'
            if probe.get('returnFailureKind') in ('viewport', 'document') and sample.get('frameMatch') is True:
                return probe['returnFailureKind'] + '-return-failure'
        return 'observation-failure'
    return 'setup-or-input-failure'


def finish(process, timeout):
    try:
        return process.wait(timeout=timeout), False
    except subprocess.TimeoutExpired:
        try:
            process.terminate()
        except ProcessLookupError:
            pass
        try:
            return process.wait(timeout=5), True
        except subprocess.TimeoutExpired:
            try:
                process.kill()
            except ProcessLookupError:
                pass
            return process.wait(timeout=5), True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--helper', type=Path, required=True)
    parser.add_argument('--evidence', type=Path, required=True)
    parser.add_argument('--variant', choices=['plain-space', 'plain-return', 'media-space'], default='plain-space')
    parser.add_argument('--escape-route', choices=['pid', 'hid'], default='pid')
    args = parser.parse_args()
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        parser.error('Run only on the disposable hosted Mac')
    root = args.evidence.resolve()
    if root != Path(os.environ['ALCOVE_INSTALLED_EVIDENCE']).resolve():
        parser.error('Require the authenticated installed evidence path')
    helper = args.helper.resolve()
    sources = Path(__file__).resolve().parent
    executable = (Path.home() / 'Applications/Alcove.app/Contents/MacOS/Alcove').resolve()
    if executable != (Path(os.environ['ALCOVE_INSTALLED_APP']) / 'Contents/MacOS/Alcove').resolve():
        parser.error('Require the exact authenticated app path')
    root.mkdir(parents=True, exist_ok=True)
    if any((root / p).exists() for p in ['owned-site.json', 'owned-window-site.json', 'installed-result.json', 'pointer/pointer-result.json']):
        parser.error('Require fresh owned fixture and result paths')
    libproc = ctypes.CDLL('/usr/lib/libproc.dylib')
    libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    libproc.proc_pidpath.restype = ctypes.c_int

    def process_path(pid):
        value = ctypes.create_string_buffer(4096)
        return value.value.decode(errors='replace') if libproc.proc_pidpath(pid, value, len(value)) > 0 else ''

    def app_pids():
        values = subprocess.check_output(['ps', '-axo', 'pid='], text=True, timeout=5).split()
        return [int(p) for p in values if is_owned(int(p))]

    def is_owned(pid):
        value = process_path(pid)
        try:
            return bool(value) and os.path.samefile(value, executable)
        except OSError:
            return False

    if app_pids():
        parser.error('An installed app process existed before this owned test')
    paths = [helper, executable, Path(__file__).resolve(), sources / 'owned-browser-site.py',
             sources / 'owned_fullscreen_site.py', sources / 'InstalledAlcoveBrowserChecks.swift',
             sources / 'InstalledFullscreenPointerChecks.swift', helper.parent / 'InstalledBrowserPointerUtilities.swift']
    media_arguments = []
    if args.variant == 'media-space':
        media = root / 'pinned-control-video.mp4'
        with urlopen('https://raw.githubusercontent.com/WebKit/WebKit/26695efdefc6076049ec50713a2c4e54b90b4d47/LayoutTests/media/content/test-25fps.mp4', timeout=45) as response:
            video = response.read(2_000_001)
        if not 0 < len(video) <= 2_000_000 or hashlib.sha256(video).hexdigest() != 'c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6':
            raise ValueError('The pinned video control failed authentication')
        with media.open('xb') as output:
            output.write(video)
        media_arguments = ['--video', str(media)]; paths.append(media)
    inputs = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    receipt = {'inputs': inputs, 'nativeExit': None, 'helperReaped': False, 'timedOut': False,
               'servers': [], 'inputsUnchanged': False, 'cleanupClean': False,
               'expectedBrowserSetupChecks': 33, 'expectedPointerChecks': 13, 'classification': 'incomplete',
               'browserSourceInjected': False, 'keyProviderInjected': False}
    receipt['variant'] = args.variant
    receipt['escapeRoute'] = args.escape_route
    receipt['generalPlainSpaceCase'] = args.variant == 'plain-space'
    system_info = Path('/System/Library/Frameworks/WebKit.framework/Resources/Info.plist')
    if system_info.is_file():
        info = plistlib.loads(system_info.read_bytes())
        receipt['systemWebKit'] = {key: info.get(key, '') for key in ['CFBundleShortVersionString', 'CFBundleVersion']}
    servers = []; native = None
    environment = dict(os.environ)
    environment['ALCOVE_FULLSCREEN_VARIANT'] = args.variant
    environment['ALCOVE_FULLSCREEN_ESCAPE_ROUTE'] = args.escape_route
    try:
        for filename, ready_name, extra in [('owned-browser-site.py', 'owned-site.json', []),
                                            ('owned_fullscreen_site.py', 'owned-window-site.json', ['--evidence', str(root / 'pointer/fixture'), '--variant', args.variant, *media_arguments])]:
            ready = root / ready_name
            with (root / (ready_name + '.log')).open('wb') as output:
                server = subprocess.Popen([sys.executable, '-u', str(sources / filename), '--ready-file', str(ready), *extra], stdout=output, stderr=subprocess.STDOUT)
            servers.append(server)
            receipt['servers'].append({'pid': server.pid, 'source': filename})
            deadline = time.monotonic() + 15
            while not ready.is_file() and time.monotonic() < deadline:
                if server.poll() is not None:
                    raise RuntimeError('Owned fixture exited before ready: ' + filename)
                time.sleep(0.05)
            site = json.loads(ready.read_text())
            if filename == 'owned-browser-site.py':
                environment['ALCOVE_INSTALLED_TEST_SITE'] = site['url']
            else:
                environment['ALCOVE_WINDOW_READY'] = str(ready)
        with (root / 'pointer-native.log').open('wb') as output:
            native = subprocess.Popen([str(helper)], env=environment, stdout=output, stderr=subprocess.STDOUT)
            receipt['helperPID'] = native.pid
            receipt['nativeExit'], receipt['timedOut'] = finish(native, 900)
            receipt['helperReaped'] = native.poll() is not None
    except Exception as error:
        receipt['driverError'] = str(error)
    finally:
        if native is not None and native.poll() is None:
            receipt['nativeExit'], receipt['timedOutDuringCleanup'] = finish(native, 1)
            receipt['helperReaped'] = native.poll() is not None
        try:
            release = subprocess.run([str(helper), '--release-owned-pointer'], env=environment, capture_output=True, text=True, timeout=10)
            receipt['pointerReleaseExit'] = release.returncode
            receipt['pointerReleaseLog'] = release.stdout + release.stderr
        except Exception as error:
            receipt['pointerReleaseError'] = str(error)
        remaining = []; forced = []; app_cleanup_ok = False
        try:
            # Allow Launch Services/kernel process accounting to finish after
            # the native helper's already-observed graceful application exit.
            deadline = time.monotonic() + 1
            while app_pids() and time.monotonic() < deadline:
                time.sleep(0.05)
            remaining = app_pids(); receipt['cleanupPIDs'] = remaining
            for pid in remaining:
                if is_owned(pid):
                    try: os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError: pass
            deadline = time.monotonic() + 10
            while app_pids() and time.monotonic() < deadline:
                time.sleep(0.1)
            for pid in app_pids():
                if is_owned(pid):
                    forced.append(pid)
                    try: os.kill(pid, signal.SIGKILL)
                    except ProcessLookupError: pass
            deadline = time.monotonic() + 5
            while app_pids() and time.monotonic() < deadline:
                time.sleep(0.1)
            app_cleanup_ok = not remaining and not forced and not app_pids()
        except Exception as error:
            receipt['appCleanupError'] = str(error)
        receipt['forcedCleanupPIDs'] = forced
        for process, item in zip(servers, receipt['servers']):
            if process.poll() is None:
                process.terminate()
            item['exit'], item['timeoutDuringCleanup'] = finish(process, 5)
            item['reaped'] = process.poll() is not None
        try:
            receipt['inputsUnchanged'] = all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest() == h for p, h in inputs.items())
        except OSError as error:
            receipt['inputCheckError'] = str(error)
        def read(name):
            path = root / name
            try:
                return json.loads(path.read_text()) if path.is_file() else None
            except (OSError, ValueError) as error:
                receipt['resultReadError'] = str(error)
                return None
        log = (root / 'pointer-native.log').read_text(errors='replace') if (root / 'pointer-native.log').is_file() else ''
        receipt['legacyForcedCleanup'] = 'OWNED_INSTALLED_CLEANUP_FORCE' in log
        receipt['cleanupClean'] = (receipt.get('pointerReleaseExit') == 0 and app_cleanup_ok
                                   and not receipt['legacyForcedCleanup'] and all(s['reaped'] for s in receipt['servers']))
        probe = read('pointer/pointer-result.json')
        receipt['classification'] = classify_result(probe, read('installed-result.json'), log,
            receipt['nativeExit'], receipt['timedOut'], receipt['inputsUnchanged'], receipt['cleanupClean'])
        if isinstance(probe, dict) and (probe.get('variant') != args.variant or probe.get('fullscreenTarget') != 'MAIN'
                                       or probe.get('escapeRoute') != args.escape_route):
            receipt['classification'] = 'invalid-evidence'
        (root / 'pointer-native-exit.json').write_text(json.dumps(receipt, indent=2) + '\n')
        print(log, flush=True)
        print('INSTALLED_POINTER_DRIVER', json.dumps({k:receipt[k] for k in ['nativeExit','timedOut','helperReaped','inputsUnchanged','cleanupClean','classification']}), flush=True)
    return 0 if receipt['classification'] == 'qualified' else 1


if __name__ == '__main__':
    sys.exit(main())
