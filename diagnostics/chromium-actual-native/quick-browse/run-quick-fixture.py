#!/usr/bin/env python3
"""Run the authenticated diagnostic bundle twice on a qualified hosted Mac."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import platform
import signal
import stat
import subprocess
import sys
import tempfile
from threading import Thread
import time


HERE = Path(__file__).resolve().parent
EXECUTABLE = 'AlcoveChromiumQuickDiagnostic'
BUNDLE_ID = 'dev.openbrowser.chromium-derived-quick-diagnostic'
RECOVERY_SHA = '3d306e87e2947a42066f051c8abb01490ab3c7b4c06cf745b87f5f2f277e7d06'
PHASE_TIMEOUT = 135


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    hash_value = hashlib.sha256()
    with path.open('rb') as file:
        for block in iter(lambda: file.read(1024 * 1024), b''):
            hash_value.update(block)
    return hash_value.hexdigest()


def runner_tools():
    def command(*args):
        return subprocess.check_output(args, text=True, timeout=15).strip()

    require(platform.system() == 'Darwin' and platform.machine() == 'arm64' and
            os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted' and
            os.environ.get('RUNNER_OS') == 'macOS', 'Require a hosted disposable macOS ARM64 runner')
    result = {'macOS': command('/usr/bin/sw_vers', '-productVersion'),
              'xcode': command('/usr/bin/xcodebuild', '-version'),
              'sdk': command('/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-version'), 'architecture': platform.machine(),
              'python': sys.version.split()[0]}
    require(result['macOS'].split('.')[0] == '26' and result['xcode'].splitlines()[0] == 'Xcode 26.5' and
            result['sdk'] == '26.5', 'Require macOS 26 with actual Xcode and SDK 26.5')
    return result


def checked_bundle(receipt_path, receipt_sha):
    require(receipt_path.is_file() and not receipt_path.is_symlink() and receipt_path.stat().st_size <= 5 * 1024 * 1024 and
            digest(receipt_path) == receipt_sha, 'Diagnostic receipt differs from its reviewed SHA-256')
    receipt = json.loads(receipt_path.read_bytes())
    require(receipt['diagnosticOnly'] is True and receipt['ordinaryApp'] is False and receipt['engineExecuted'] is False and
            receipt['executable'] == EXECUTABLE and receipt['bundleIdentifier'] == BUNDLE_ID and
            receipt['recoveryPatchSHA256'] == RECOVERY_SHA and receipt['compilerExits'] == [0, 0] and
            receipt['sdkVersion'] == '26.5', 'Receipt is not for the reviewed diagnostic build')
    app = receipt_path.parent / (EXECUTABLE + '.app')
    executable = app / 'Contents/MacOS' / EXECUTABLE
    info = app / 'Contents/Info.plist'
    require(app.is_dir() and not app.is_symlink() and digest(info) == receipt['infoSHA256'], 'Diagnostic bundle or Info.plist differs')
    settings = plistlib.loads(info.read_bytes())
    require(settings['CFBundleExecutable'] == EXECUTABLE and settings['CFBundleIdentifier'] == BUNDLE_ID,
            'Refusing a different app executable or identity')
    require(executable.relative_to(app).as_posix() in receipt['imageSHA256'], 'Diagnostic owner omitted from the image inventory')
    for name, sha in receipt['imageSHA256'].items():
        image = app / name
        require(not image.is_symlink() and image.is_file() and image.resolve().is_relative_to(app) and digest(image) == sha,
                'Native image differs: ' + name)
    frameworks = app / 'Contents/Frameworks'
    framework = frameworks / 'Chromium Framework.framework'
    actual = {path.relative_to(frameworks).as_posix(): path for path in [framework, *framework.rglob('*')]}
    require(set(actual) == set(receipt['frameworkInventory']), 'Diagnostic framework membership differs')
    for name, expected in receipt['frameworkInventory'].items():
        path = actual[name]
        require(stat.S_IMODE(path.lstat().st_mode) == expected['mode'], 'Framework member mode differs: ' + name)
        if expected['type'] == 'link':
            require(path.is_symlink() and os.readlink(path) == expected['target'] and path.resolve(strict=True).is_relative_to(framework),
                    'Framework link differs: ' + name)
        elif expected['type'] == 'file':
            require(not path.is_symlink() and path.is_file() and path.stat().st_size == expected['bytes'] and digest(path) == expected['sha256'],
                    'Framework file differs: ' + name)
        else:
            require(expected['type'] == 'directory' and not path.is_symlink() and path.is_dir(), 'Framework folder differs: ' + name)
    return executable, receipt


def child_exited(process):
    # Keep the group leader's PID reserved until the final group signal.
    return os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None


def remaining(deadline):
    return max(0, deadline - time.monotonic())


def wait_for_exit(process, deadline):
    while not child_exited(process):
        delay = remaining(deadline)
        if delay == 0:
            return False
        time.sleep(min(0.05, delay))
    return True


def terminate_group(process, reader):
    def send(sig, deadline):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            return 'group-absent'
        except PermissionError:
            # Darwin may refuse a signal to an already-exited leader.
            if not child_exited(process):
                raise
            reader.join(timeout=remaining(deadline))
            if reader.is_alive():
                raise
            return 'refused-after-leader-exit-and-log-eof'
        return 'sent'

    dispositions = {}
    grace = time.monotonic() + 3
    try:
        dispositions['SIGTERM'] = send(signal.SIGTERM, grace)
        wait_for_exit(process, grace)
        # A helper can still be draining after its browser owner exits.
        reader.join(timeout=remaining(grace))
    finally:
        try:
            dispositions['SIGKILL'] = send(signal.SIGKILL, time.monotonic() + 3)
        finally:
            process.wait(timeout=5)
    return dispositions


def stop_loopback(server):
    # The owned Python HTTP server uses threads in its single child process.
    try:
        if not child_exited(server):
            os.kill(server.pid, signal.SIGINT)
            if not wait_for_exit(server, time.monotonic() + 3):
                os.kill(server.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except PermissionError:
        if not child_exited(server):
            raise
    finally:
        server.wait(timeout=5)


def phase_result(phase, config, executable, output, env):
    root = Path(config['rootPath'])
    config_path = root / (phase + '-input.json')
    config_path.write_text(json.dumps({'phase': phase, 'root': root.as_uri(), 'urls': config['urls']}) + '\n')
    fixture_env = dict(env, ALCOVE_DERIVED_QUICK_FIXTURE_INPUT=str(config_path))
    tail = bytearray()
    prefix = bytearray()
    total = 0
    limit = 128 * 1024
    process = subprocess.Popen([str(executable)], cwd=root, env=fixture_env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)

    def receive():
        nonlocal total
        with process.stdout as stream:
            for block in iter(lambda: stream.read(8192), b''):
                total += len(block)
                prefix.extend(block[:max(0, limit - len(prefix))])
                tail.extend(block)
                del tail[:max(0, len(tail) - limit)]

    reader = Thread(target=receive, daemon=True)
    reader.start()
    try:
        timed_out = not wait_for_exit(process, time.monotonic() + PHASE_TIMEOUT)
    finally:
        try:
            group_signals = terminate_group(process, reader)
        finally:
            reader.join(timeout=3)
            (output / (phase + '-start.log')).write_bytes(prefix)
            (output / (phase + '-tail.log')).write_bytes(tail)
    require(not reader.is_alive(), 'Diagnostic process log did not drain after its process group exited')
    result = {'pid': process.pid, 'childExit': process.returncode, 'timedOut': timed_out, 'logBytes': total,
              'groupSignals': group_signals}
    report = root / (phase + '.json')
    if report.is_file() and not report.is_symlink() and report.stat().st_size <= 32000:
        data = report.read_bytes()
        (output / (phase + '.json')).write_bytes(data)
        result['report'] = json.loads(data)
    (output / (phase + '-process.json')).write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    return result


def phase_accepted(result, phase, urls):
    report = result.get('report', {})
    routes = ('start', 'after-primary') if phase == 'create' else ('rapid',)
    return (not result['timedOut'] and result['childExit'] == 0 and report.get('phase') == phase and
            report.get('process') == result['pid'] and report.get('quitRequested') is True and not report.get('failure') and
            len(report.get('assertions', [])) == (7 if phase == 'create' else 9) and
            report.get('ownedKeyDowns') == sum(len(urls[route]) + 2 for route in routes) and
            len(report.get('physicalCloses', [])) >= 1)


def observed_urls(server, server_log):
    deadline = time.monotonic() + 7
    while time.monotonic() < deadline:
        require(not child_exited(server), 'Owned test HTTP server exited before giving its URLs')
        line = server_log.read_bytes().partition(b'\n')
        if line[1]:
            return json.loads(line[0])['urls']
        time.sleep(0.05)
    raise ValueError('Owned test HTTP server did not become ready')


def run(options):
    toolchain = runner_tools()
    receipt_path = options.receipt.absolute()
    executable, build = checked_bundle(receipt_path, options.receipt_sha256)
    loopback = HERE / 'loopback_quick_fixture.py'
    require(digest(loopback) == options.loopback_sha256, 'Owned loopback stimulus changed')
    output = options.evidence.parent.resolve(strict=True) / options.evidence.name
    require(not output.exists() and not output.is_symlink(), 'Require an empty evidence destination')
    output.mkdir(mode=0o700)
    allow = ('PATH', 'HOME', 'TMPDIR', 'USER', 'LOGNAME', 'LANG', 'DEVELOPER_DIR', 'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT', 'RUNNER_OS')
    env = {name: os.environ[name] for name in allow if name in os.environ}
    temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    env['RUNNER_TEMP'] = str(temp)
    result = {'diagnosticOnly': True, 'ordinaryAppLaunched': False, 'toolchain': toolchain,
              'buildReceiptSHA256': options.receipt_sha256, 'loopbackSHA256': options.loopback_sha256,
              'appSourceCommit': build['appSourceCommit'], 'fixtureEntrySHA256': build['fixtureEntrySHA256'],
              'checks': {}, 'productQualified': False}
    with tempfile.TemporaryDirectory(prefix='alcove-quick-fixture-', dir=temp) as directory:
        root = Path(directory).resolve(strict=True)
        (root / 'Application Support').mkdir(mode=0o700)
        with open(root / 'key', 'xb', opener=lambda path, flags: os.open(path, flags, 0o600)) as key:
            key.write(os.urandom(32))
        server_log = output / 'loopback.log'
        with server_log.open('xb') as stream:
            server = subprocess.Popen([sys.executable, '-B', str(loopback), '--seconds', '330'], cwd=root, env=env,
                                      stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
            try:
                urls = observed_urls(server, server_log)
                config = {'rootPath': str(root), 'urls': urls}
                first = phase_result('create', config, executable, output, env)
                result['checks']['create'] = phase_accepted(first, 'create', urls)
                if result['checks']['create']:
                    checked_bundle(receipt_path, options.receipt_sha256)
                    second = phase_result('resume', config, executable, output, env)
                    result['checks']['resume'] = (first['pid'] != second['pid'] and phase_accepted(second, 'resume', urls))
                    observed = second.get('report', {})
                    result['rapidPreCloseModelLagObserved'] = observed.get('rapidPreMergeObserved')
                    result['rapidPhysicalCloseOutcome'] = observed.get('rapidOutcome')
                    result['rapidRecoveryBranchObserved'] = (
                        result['checks']['resume'] and observed.get('rapidOutcome') == 'prior-row-recoverable')
                    result['rapidUnmergedAtPhysicalCloseQualified'] = False
                else:
                    result['resumeDisposition'] = 'requires-successful-create-and-clean-exit'
            except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
                result['failure'] = str(error)
            finally:
                stop_loopback(server)
    try:
        checked_bundle(receipt_path, options.receipt_sha256)
        require(digest(loopback) == options.loopback_sha256, 'Loopback stimulus changed during native checks')
        result['bundleReverified'] = True
    except (OSError, ValueError, KeyError) as error:
        result['postflightFailure'] = str(error)
    result['basicDiagnosticPassed'] = (result['checks'].get('create') is True and result['checks'].get('resume') is True and
                                       result.get('bundleReverified') is True and 'failure' not in result)
    (output / 'native-diagnostic.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    return 0 if result['basicDiagnosticPassed'] else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--receipt-sha256', required=True)
    parser.add_argument('--loopback-sha256', required=True)
    parser.add_argument('--evidence', required=True, type=Path)
    try:
        return run(parser.parse_args())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print('Native diagnostic refused or failed: ' + str(error), file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
