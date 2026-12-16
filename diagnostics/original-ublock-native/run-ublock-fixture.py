#!/usr/bin/env python3
"""Verify a prebuilt diagnostic or run it on its matching hosted or disposable Mac."""
import argparse
from contextlib import closing, contextmanager
import errno
from importlib.util import module_from_spec, spec_from_file_location
from itertools import chain
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import select
import signal
import stat
import subprocess
import sys
import tempfile
from threading import Thread
import time
from typing import NamedTuple
import uuid


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SPEC = spec_from_file_location('alcove_ublock_packager', HERE / 'prepare-ublock-fixture.py')
RECIPE = module_from_spec(SPEC)
SPEC.loader.exec_module(RECIPE)
PACKAGER = RECIPE.load_packager()
PREVIEW, VERIFIER, SOURCE = PACKAGER.PREVIEW, PACKAGER.VERIFIER, PACKAGER.SOURCE
require = SOURCE.require
LOG_LIMIT = 128 * 1024
FILE_LIMIT = 400 * 1024 * 1024
DISPOSABLE_PATH = '/usr/bin:/bin:/usr/sbin:/sbin'
CI_MARKERS = ('CI', 'GITHUB_ACTIONS', 'RUNNER_OS', 'RUNNER_ENVIRONMENT', 'RUNNER_TEMP',
              'BUILDKITE', 'GITLAB_CI', 'JENKINS_URL', 'CIRCLECI', 'TF_BUILD')
CONSENT = (
    'normal reviewer pressed Install uBlock Origin',
    'private reviewer pressed Install and Allow Private Access',
    'normal manager reviewer pressed Remove',
)
CATALOG = (
    'normal initially absent', 'normal enabled, private access off',
    'normal private access still off after private opt-in', 'normal disabled',
    'normal re-enabled before removal', 'normal uninstalled',
)
PROBES = (
    ('normal initially allowed', 'normal', True),
    ('private before either install', 'private', True),
    ('normal enabled blocks the script', 'normal', False),
    ('private still allowed after normal install', 'private', True),
    ('explicitly opted-in private blocks the script', 'private', False),
    ('normal disabled allows the script again', 'normal', True),
    ('private remains blocked when normal is disabled', 'private', False),
    ('normal re-enabled blocks again', 'normal', False),
    ('normal uninstall restores the script', 'normal', True),
    ('private remains blocked after normal uninstall', 'private', False),
    ('fresh private group starts without inherited filtering', 'fresh', True),
)


def runner_tools():
    require(platform.system() == 'Darwin' and platform.machine() == 'arm64'
            and os.environ.get('GITHUB_ACTIONS') == 'true'
            and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
            and os.environ.get('RUNNER_OS') == 'macOS', 'Require a disposable GitHub-hosted macOS ARM64 runner')

    def command(*args):
        return subprocess.check_output(args, text=True, timeout=15).strip()

    macos = command('/usr/bin/sw_vers', '-productVersion')
    xcode = command('/usr/bin/xcodebuild', '-version')
    sdk = command('/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-version')
    require(macos.split('.')[0] == '26' and xcode.partition('\n')[0] == 'Xcode 26.5'
            and sdk == '26.5', 'Require macOS 26 and actual Xcode and SDK 26.5')
    return {'macOS': macos, 'xcode': xcode, 'sdk': sdk, 'architecture': platform.machine()}


def disposable_mac_tools():
    require(os.environ.get('ALCOVE_DISPOSABLE_MAC') == '1' and not any(key in os.environ for key in CI_MARKERS),
            'Disposable Mac execution requires ALCOVE_DISPOSABLE_MAC=1 outside CI')
    require(platform.system() == 'Darwin' and platform.machine() == 'arm64' and os.getuid() == os.geteuid() != 0,
            'Require a non-root Apple silicon Mac session')
    # Packaging checked the exact compiler and SDK. A guest only consumes the
    # prebuilt owner and independently replays its recorded provenance.
    macos = subprocess.check_output(['/usr/bin/sw_vers', '-productVersion'], env={'PATH': DISPOSABLE_PATH},
                                    text=True, timeout=15).strip()
    require(macos.split('.')[0] == '26', 'Disposable Mac execution requires macOS 26')
    return {'macOS': macos, 'architecture': 'arm64', 'executionTarget': 'disposable-mac'}


@contextmanager
def launch_environment(disposable):
    if not disposable:
        allow = ('PATH', 'HOME', 'TMPDIR', 'USER', 'LOGNAME', 'LANG', 'DEVELOPER_DIR', 'GITHUB_ACTIONS',
                 'RUNNER_ENVIRONMENT', 'RUNNER_OS')
        environment = {name: os.environ[name] for name in allow if name in os.environ}
        runner_temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
        environment['RUNNER_TEMP'] = str(runner_temp)
        yield runner_temp, environment
        return

    parent = Path(tempfile.gettempdir()).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix='alcove-disposable-mac-', dir=parent) as temporary:
        root = Path(temporary)
        metadata = root.lstat()
        require(stat.S_ISDIR(metadata.st_mode) and metadata.st_uid == os.getuid()
                and stat.S_IMODE(metadata.st_mode) == 0o700 and root.resolve(strict=True) == root,
                'Require a private, owned disposable Mac directory')
        home, tmp = root / 'home', root / 'tmp'
        home.mkdir(mode=0o700)
        tmp.mkdir(mode=0o700)
        yield root, {'PATH': DISPOSABLE_PATH, 'HOME': str(home), 'TMPDIR': str(tmp), 'LANG': 'en_US.UTF-8',
                     'ALCOVE_DISPOSABLE_MAC': '1', 'ALCOVE_DISPOSABLE_MAC_ROOT': str(root)}


class LocalApproval(NamedTuple):
    app_source_commit: str
    approval_sha256: str


def check_local_build(engine, receipt, local, verifier, approved, recipe):
    # The package contains all approved inputs except the compressed framework.
    # Replay the local build receipts against a private snapshot before trusting
    # their SDK and Git identities. The installed framework is checked below.
    require(engine.resolve(strict=True) == engine, 'Redirected local producer resources')
    with tempfile.TemporaryDirectory(prefix='alcove-check-diagnostic-') as directory:
        work = Path(directory)
        snapshot = work / 'producer'
        for name, pin in approved['files'].items():
            if name != VERIFIER.FRAMEWORK_ARCHIVE:
                VERIFIER.copy_approved(engine, snapshot, name, pin)
        compiler = verifier.check_receipt(snapshot, approved)['localCompiler']
        require(receipt['frameworkSource']['localCompiler'] == compiler
                and receipt['sdkSettingsSHA256'] == compiler['sdkSettingsSHA256'],
                'Diagnostic was built with a different local compiler or SDK')
        VERIFIER.check_inventory(receipt['frameworkInventory'],
                                 SOURCE.object_from_json((snapshot / VERIFIER.FRAMEWORK_INVENTORY).read_bytes()))
        frozen = PACKAGER.freeze_app_source(local.app_source_commit, work / 'app', PACKAGER.LOCAL_BUILD_SCRIPTS)
        require(receipt['appSourceSHA256'] == frozen, 'Local diagnostic app inputs differ from the selected Git commit')
        _, diagnostic = RECIPE.frozen_diagnostic(local.app_source_commit, work / 'diagnostic', PACKAGER, recipe)
        require(receipt['fixtureSHA256'] == diagnostic, 'Local diagnostic fixture differs from the selected Git commit')


def checked_bundle(receipt_path, approved_sha, recipe=RECIPE.UBLOCK_RECIPE, *, local=None):
    executable_name, bundle_id = recipe.executable, recipe.bundle_id
    raw = SOURCE.read_bounded(receipt_path.parent, receipt_path.name, 5 * 1024 * 1024)
    require(SOURCE.hex_digest(approved_sha, 64) and SOURCE.digest(raw) == approved_sha,
            'Diagnostic receipt differs from its reviewed SHA-256')
    receipt = SOURCE.object_from_json(raw)
    if recipe.disposable_mac:
        require(local is not None and receipt.get('executionTarget') == 'disposable-mac'
                and receipt.get('productQualified') is False, 'Require a local disposable Mac diagnostic receipt')
    else:
        require('executionTarget' not in receipt, 'A disposable Mac receipt cannot authorize a hosted diagnostic')
    require(receipt.get('diagnosticOnly') is True and receipt.get('engineExecuted') is False
            and receipt.get('bundleSealed') is False and receipt.get(recipe.qualification) is False
            and receipt.get('executable') == executable_name and receipt.get('bundleIdentifier') == bundle_id
            and receipt.get('compilerExits') == [0, 0] and SOURCE.hex_digest(receipt.get('appSourceCommit'), 40)
            and SOURCE.hex_digest(receipt.get('sdkSettingsSHA256'), 64), 'Receipt is not for the reviewed diagnostic build')
    if local is not None:
        require(receipt['appSourceCommit'] == local.app_source_commit and receipt['approvalSHA256'] == local.approval_sha256,
                'Local diagnostic source or approval differs from the reviewed inputs')
    inputs = (*recipe.swift, *recipe.support, RECIPE.PREPARER)
    require(receipt['fixtureSHA256'] == {
        name: SOURCE.digest(SOURCE.read_bounded(REPO, name, 128 * 1024)) for name in inputs
    }, 'Diagnostic build used different fixture sources')
    app = receipt_path.parent / (executable_name + '.app')
    contents = app / 'Contents'
    frameworks = contents / 'Frameworks'
    executable = contents / 'MacOS' / executable_name
    raw_info = SOURCE.read_bounded(contents, 'Info.plist', 512 * 1024)
    info = plistlib.loads(raw_info)
    require(info['CFBundleExecutable'] == executable_name and info['CFBundleIdentifier'] == bundle_id
            and SOURCE.digest(raw_info) == receipt['infoSHA256'] and contents.resolve(strict=True) == contents,
            'Diagnostic bundle identity or Info.plist differs')
    engine = contents / 'Resources/DerivedEngineSource'
    verifier = PACKAGER.producer_verifier(local is not None)
    approved = verifier.read_approval(engine / 'approved-inputs.json', receipt['approvalSHA256'])
    framework_source = receipt['frameworkSource']
    require(info['AlcoveChromiumEngineSource'] == approved['provenance']['derivedCommit']
            and framework_source['approvedArtifact'] == approved['provenance']
            and framework_source['frameworkImage'] == approved['image']
            and framework_source['machoInspection'] == 'passed'
            and framework_source['runtimeQualified'] is False, 'Derived engine source or build inspection differs')
    if local is not None:
        check_local_build(engine, receipt, local, verifier, approved, recipe)
    else:
        require('localCompiler' not in framework_source, 'Hosted diagnostic cannot claim a local compiler')
    framework = frameworks / PREVIEW.FRAMEWORK
    require(framework.resolve(strict=True) == framework and {p.name for p in frameworks.iterdir()} == {PREVIEW.FRAMEWORK},
            'Extra or redirected framework directory')
    expected = receipt['frameworkInventory']
    require(0 < len(expected) <= 4096, 'Invalid framework inventory size')
    expanded = 0
    for path in chain((framework,), framework.rglob('*')):
        name = path.relative_to(frameworks).as_posix()
        require(name in expected, 'Unexpected framework member: ' + name)
        metadata = path.lstat()
        if stat.S_ISREG(metadata.st_mode):
            size = metadata.st_size
            expanded += size
            require(size == expected[name].get('bytes') and size <= FILE_LIMIT and expanded <= 2 * 1024**3,
                    'Framework member size differs or exceeds the bound: ' + name)
    require(PREVIEW.inventory(framework) == expected, 'Diagnostic framework inventory differs')
    roles = VERIFIER.framework_roles(framework)
    main_image = expected[VERIFIER.versioned_image(framework).relative_to(frameworks).as_posix()]
    require({key: main_image[key] for key in ('bytes', 'sha256')} == approved['image'],
            'Diagnostic framework image differs from the approved engine')
    require(sorted(p.relative_to(framework).as_posix() for p in roles) == framework_source['reviewedRolePaths'],
            'Framework native roles differ from the build receipt')
    images = receipt['imagesSHA256']
    owner = executable.relative_to(app).as_posix()
    require(set(images) == {owner, *(p.relative_to(app).as_posix() for p in roles)},
            'Diagnostic image inventory differs from actual native roles')
    require(all(images[p.relative_to(app).as_posix()] == expected[p.relative_to(frameworks).as_posix()]['sha256']
                for p in roles), 'Diagnostic framework image hashes differ')
    owner_mode = executable.lstat().st_mode
    require(executable.resolve(strict=True) == executable and stat.S_ISREG(owner_mode) and owner_mode & 0o111
            and {p.name for p in executable.parent.iterdir()} == {executable_name}
            and 0 < executable.stat().st_size <= FILE_LIMIT and PREVIEW.digest(executable) == images[owner],
            'Diagnostic owner differs')
    return executable, receipt


def require_process_support():
    if callable(getattr(os, 'waitid', None)) and all(
            hasattr(os, flag) for flag in ('P_PID', 'WEXITED', 'WNOHANG', 'WNOWAIT')):
        return 'waitid'
    require(sys.platform == 'darwin' and callable(getattr(select, 'kqueue', None))
            and callable(getattr(select, 'kevent', None))
            and all(hasattr(select, flag) for flag in ('KQ_FILTER_PROC', 'KQ_EV_ADD', 'KQ_EV_ONESHOT',
                                                       'KQ_NOTE_EXIT', 'KQ_EV_ERROR')),
            'Execution requires os.waitid with WNOWAIT or macOS kqueue process notifications.')
    return 'kqueue'


def mac_child_exited(pid):
    # The Command Line Tools' Python 3.9 omits os.waitid. Observe only our
    # unreaped child. Darwin reports ESRCH when it exited before registration.
    watch = select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                          fflags=select.KQ_NOTE_EXIT)
    with closing(select.kqueue()) as queue:
        try:
            events = queue.control([watch], 1, 0)
        except ProcessLookupError:
            return True
    if not events:
        return False
    event = events[0]
    if event.flags & select.KQ_EV_ERROR:
        if event.data == errno.ESRCH:
            return True
        raise OSError(event.data, os.strerror(event.data))
    return bool(event.fflags & select.KQ_NOTE_EXIT)


class OwnedProcess:
    def __init__(self, argv, cwd, environment):
        self.observer = require_process_support()
        self.prefix = bytearray()
        self.tail = bytearray()
        self.total = 0
        self.process = subprocess.Popen(argv, cwd=cwd, env=environment, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.reader = Thread(target=self.drain, daemon=True)
        self.reader.start()

    def drain(self):
        with self.process.stdout as stream:
            for chunk in iter(lambda: os.read(stream.fileno(), 8192), b''):
                self.total += len(chunk)
                self.prefix.extend(chunk[:max(0, LOG_LIMIT - len(self.prefix))])
                self.tail.extend(chunk)
                del self.tail[:max(0, len(self.tail) - LOG_LIMIT)]

    def exited(self):
        # Keep the group leader's PID reserved until all group signals are sent.
        if self.observer == 'kqueue':
            return mac_child_exited(self.process.pid)
        return os.waitid(os.P_PID, self.process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None

    def wait(self, seconds):
        return self.wait_until(time.monotonic() + seconds)

    def wait_until(self, deadline):
        while not self.exited():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            time.sleep(min(0.05, remaining))
        return True

    def first_line(self, seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            line, end, _ = bytes(self.prefix).partition(b'\n')
            if end and not self.exited():
                return line
            if self.exited():
                break
            time.sleep(0.05)
        raise ValueError('Owned process did not publish a readiness line')

    def finish(self, output, label, graceful_signal):
        signals = []
        deadline = time.monotonic() + 3

        def send(sig):
            try:
                os.killpg(self.process.pid, sig)
                disposition = 'sent'
            except ProcessLookupError:
                disposition = 'group-absent'
            except PermissionError:
                # Darwin can refuse a signal to a group with just its
                # unreaped leader. An open pipe still requires cleanup.
                if not self.exited():
                    raise
                self.reader.join(timeout=max(0, deadline - time.monotonic()))
                if self.reader.is_alive():
                    raise
                disposition = 'refused-after-leader-exit-and-log-eof'
            signals.append({'signal': sig.name, 'disposition': disposition})

        try:
            send(graceful_signal)
            # A helper can inherit the pipe and finish after the owner exits.
            # Keep the leader reserved while both share one grace period.
            if self.wait_until(deadline):
                self.reader.join(timeout=max(0, deadline - time.monotonic()))
        finally:
            try:
                send(signal.SIGKILL)
            finally:
                try:
                    self.process.wait(timeout=5)
                finally:
                    self.reader.join(timeout=3)
                    (output / (label + '-start.log')).write_bytes(self.prefix)
                    (output / (label + '-tail.log')).write_bytes(self.tail)
        return {'pid': self.process.pid, 'exit': self.process.returncode,
                'logBytes': self.total, 'logDrained': not self.reader.is_alive(), 'groupSignals': signals}


def origin_from_line(raw):
    message = SOURCE.object_from_json(raw)
    origin = message.get('origin')
    match = re.fullmatch(r'http://127\.0\.0\.1:([1-9][0-9]{0,4})', origin or '')
    require(set(message) == {'origin'} and match and int(match[1]) <= 65535, 'Invalid owned loopback origin')
    return origin


def check_observations(report, server, pid, origin):
    release = SOURCE.object_from_json(SOURCE.read_bounded(HERE, 'official-filter-source.json', 8192))
    require(type(report.get('process')) is int and report['process'] == pid, 'Native report PID differs from the launched owner')
    require(not report.get('failure') and report.get('release') == release['releaseTag']
            and report.get('releaseArchiveBytes') == release['archiveBytes']
            and report.get('releaseSHA256') == release['archiveSHA256']
            and re.fullmatch(r'[a-p]{32}', report.get('extensionID') or ''), 'Native release or installation evidence differs')
    require(report.get('catalogTransitions') == list(CATALOG) and report.get('consentActions') == list(CONSENT)
            and len(report.get('probes', [])) == len(PROBES), 'Native action or probe sequence is incomplete')
    require(server.get('origin') == origin, 'HTTP records are from a different loopback origin')
    groups = {}
    tokens = set()
    for probe, (step, group, allowed) in zip(report['probes'], PROBES):
        token = probe['token']
        require(re.fullmatch(r'[0-9a-f]{32}', token) and token not in tokens, 'Missing or repeated probe token')
        tokens.add(token)
        expected = {'page': 1, 'control': 1, 'ad': int(allowed)}
        requests = server['requests'].get(token, {})
        native_requests = probe['requests']
        require(requests == expected and all(type(count) is int for count in requests.values())
                and native_requests == {'token': token, **expected}
                and all(type(native_requests[key]) is int for key in expected),
                'Native or independent HTTP request counts differ: ' + step)
        title = f'Alcove uBlock {token} control=loaded ad={"loaded" if allowed else "error"}'
        require(probe['title'] == title and probe['step'] == step and probe['allowedExpected'] is allowed
                and probe['privateWindow'] is (group != 'normal') and type(probe['tab']) is int
                and type(probe['document']) is int and probe['document'] > 0, 'Renderer observation differs: ' + step)
        profile = uuid.UUID(probe['profile'])
        owner = uuid.UUID(probe['owner'])
        directory = probe['profileDirectory']
        storage = uuid.UUID(directory.removeprefix('Alcove-'))
        require(directory == 'Alcove-' + str(storage) and (profile == storage) == (group == 'normal'),
                'Renderer profile directory differs: ' + step)
        identity = (owner, profile, storage)
        require(groups.setdefault(group, identity) == identity, 'Native owner or profile changed during: ' + step)
    identities = tuple(groups.values())
    require(len({entry[0] for entry in identities}) == len(groups)
            and len({entry[2] for entry in identities}) == len(groups), 'Native probe groups were not distinct')
    require(set(server['requests']) == tokens, 'Unexpected owned HTTP requests')


def retain_record(path, output):
    data = SOURCE.read_bounded(path.parent, path.name, 128 * 1024)
    (output / path.name).write_bytes(data)
    return SOURCE.object_from_json(data)


ERRORS = (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException, subprocess.SubprocessError)


def run(options):
    smoke = options.core_smoke
    recipe = RECIPE.select_recipe(options)
    if not options.verify_only:
        require_process_support()
        tools = disposable_mac_tools() if recipe.disposable_mac else runner_tools()
    local = LocalApproval(options.app_source_commit, options.approval_sha256) if options.local_producer else None
    receipt = options.receipt.parent.resolve(strict=True) / options.receipt.name
    executable, build = checked_bundle(receipt, options.receipt_sha256, recipe, local=local)
    loopback = REPO / RECIPE.CORE_SMOKE / 'loopback_core_smoke.py' if smoke else HERE / 'loopback_ublock.py'
    if options.sidebar_motion:
        loopback = REPO / RECIPE.SIDEBAR_MOTION / 'loopback_sidebar_motion.py'
    loopback_data = SOURCE.read_bounded(loopback.parent, loopback.name, 128 * 1024)
    require(SOURCE.digest(loopback_data) == options.loopback_sha256, 'Owned loopback source differs')
    if recipe.support:
        require(build['fixtureSHA256'][loopback.relative_to(REPO).as_posix()] == options.loopback_sha256,
                'Loopback bytes differ from the Git-bound package receipt')
    if options.verify_only:
        verified = {'verified': True, 'engineExecuted': False, 'productQualified': False,
                    'appSourceCommit': build['appSourceCommit'], 'approvalSHA256': build['approvalSHA256'],
                    'producer': build['frameworkSource']['approvedArtifact'], 'executable': recipe.executable}
        if recipe.disposable_mac:
            verified['executionTarget'] = 'disposable-mac'
        print(json.dumps(verified))
        return 0
    output = options.evidence.parent.resolve(strict=True) / options.evidence.name
    output.mkdir(mode=0o700)
    result = {'diagnosticOnly': True, 'productQualified': False, 'diagnosticPassed': False, 'toolchain': tools,
              'buildReceiptSHA256': options.receipt_sha256, 'loopbackSHA256': options.loopback_sha256,
              'appSourceCommit': build['appSourceCommit']}
    if local is not None:
        result.update(approvalSHA256=local.approval_sha256, localCompiler=build['frameworkSource']['localCompiler'],
                      producer=build['frameworkSource']['approvedArtifact'])
    if smoke:
        result['diagnostic'] = 'core-smoke'
    if recipe.disposable_mac:
        result.update(executionTarget='disposable-mac', executable=recipe.executable,
                      diagnostic='core-smoke' if smoke else 'original-ublock')
    smoke_token = uuid.uuid4().hex if smoke else None
    prefix = 'alcove-core-smoke-' if smoke else 'alcove-ublock-fixture-'
    with launch_environment(recipe.disposable_mac) as (runner_temp, environment), \
            tempfile.TemporaryDirectory(prefix=prefix, dir=runner_temp) as temporary:
        root = Path(temporary)
        server_records = root / 'loopback-requests.json'
        native_records = root / ('native-core-smoke.json' if smoke else 'native-original-ublock.json')
        input_file = root / 'input.json'
        # Run the approved bytes already read, inside the exact scratch directory.
        owned_loopback = root / loopback.name
        owned_loopback.write_bytes(loopback_data)
        server = None
        try:
            server_command = [sys.executable, '-I', '-B', str(owned_loopback),
                              '--seconds', '200' if smoke else '780', '--records', str(server_records)]
            if smoke:
                server_command += ['--token', smoke_token]
            server = OwnedProcess(server_command, root, environment)
            origin = origin_from_line(server.first_line(8))
            result['origin'] = origin
            configuration = {'root': root.as_uri(), 'origin': origin}
            input_variable = 'ALCOVE_UBLOCK_DIAGNOSTIC_INPUT'
            if smoke:
                configuration['token'] = smoke_token
                input_variable = 'ALCOVE_CORE_SMOKE_INPUT'
            input_file.write_text(json.dumps(configuration) + '\n')
            owner_env = dict(environment)
            owner_env[input_variable] = str(input_file)
            owner = OwnedProcess([str(executable)], root, owner_env)
            try:
                result['timedOut'] = not owner.wait(180 if smoke else 720)
            finally:
                result['owner'] = owner.finish(output, 'owner', signal.SIGTERM)
        except ERRORS + (KeyboardInterrupt,) as error:
            result['launchFailure'] = str(error) or type(error).__name__
        finally:
            if server is not None:
                try:
                    result['server'] = server.finish(output, 'loopback', signal.SIGINT)
                except ERRORS as error:
                    result['serverFailure'] = str(error)
        records = {}
        for role, path in (('native', native_records), ('loopback', server_records)):
            try:
                records[role] = retain_record(path, output)
            except ERRORS as error:
                result[role + 'RecordFailure'] = str(error)
    try:
        checked_bundle(receipt, options.receipt_sha256, recipe, local=local)
        require(SOURCE.read_bounded(loopback.parent, loopback.name, 128 * 1024) == loopback_data,
                'Loopback source changed during the run')
        result['bundleReverified'] = True
        require('launchFailure' not in result and result.get('timedOut') is False
                and result.get('owner', {}).get('exit') == 0 and result['owner']['logDrained']
                and result.get('server', {}).get('exit') == 0 and result['server']['logDrained'],
                'Diagnostic owner or owned HTTP server did not exit cleanly')
        if smoke:
            spec = spec_from_file_location('core_smoke_observations', loopback.with_name('check_core_smoke.py'))
            checks = module_from_spec(spec)
            spec.loader.exec_module(checks)
            checks.check_observations(records['native'], records['loopback'], result['owner']['pid'], result['origin'], smoke_token)
        else:
            check_observations(records['native'], records['loopback'], result['owner']['pid'], result['origin'])
        result['diagnosticPassed'] = True
    except ERRORS as error:
        result['failure'] = str(error)
    (output / 'native-diagnostic.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    return 0 if result['diagnosticPassed'] else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--receipt-sha256', required=True)
    parser.add_argument('--loopback-sha256', required=True)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--evidence', type=Path, help='Run the diagnostic on its matching Mac')
    action.add_argument('--verify-only', action='store_true', help='Inspect the prebuilt package without launching it')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--core-smoke', action='store_true')
    mode.add_argument('--sidebar-motion', action='store_true', help='Verify the separate sidebar motion diagnostic')
    parser.add_argument('--local-producer', action='store_true', help='Require local compiler provenance')
    parser.add_argument('--disposable-mac', action='store_true',
                        help='Use the local-producer diagnostic built for a disposable Mac outside CI')
    parser.add_argument('--app-source-commit', help='Reviewed app commit for a local build')
    parser.add_argument('--approval-sha256', help='Reviewed local engine approval digest')
    options = parser.parse_args()
    if options.disposable_mac and (not options.local_producer or options.sidebar_motion):
        parser.error('--disposable-mac requires --local-producer and supports only uBlock or --core-smoke')
    if options.sidebar_motion and not options.verify_only:
        parser.error('Use the dedicated sidebar motion runner for execution')
    if options.local_producer:
        if not SOURCE.hex_digest(options.app_source_commit, 40) or not SOURCE.hex_digest(options.approval_sha256, 64):
            parser.error('--local-producer requires --app-source-commit and --approval-sha256')
    elif options.app_source_commit is not None or options.approval_sha256 is not None:
        parser.error('Local engine approval and app source arguments require --local-producer')

    def interrupted(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    try:
        return run(options)
    except ERRORS + (KeyboardInterrupt,) as error:
        label = RECIPE.select_recipe(options).display_name
        print(label + ' diagnostic refused: ' + (str(error) or type(error).__name__), file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
