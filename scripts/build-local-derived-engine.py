#!/usr/bin/env python3
"""Compile the locked Chromium framework on an owned, persistent Apple silicon Mac."""

import argparse
from contextlib import contextmanager
import fcntl
import gzip
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import re
import selectors
import plistlib
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time


def sibling(filename):
    spec = spec_from_file_location(filename, Path(__file__).with_name(filename))
    module = module_from_spec(spec)
    previous = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = previous
    return module


HOSTED = sibling('build-hosted-derived-engine.py')
READINESS = sibling('local-engine-compiler-readiness.py')
BuildError, require, digest = HOSTED.BuildError, HOSTED.require, HOSTED.digest
REPO = HOSTED.REPOSITORY
STATE = 'local-compiler.json'
PROVENANCE = {'kind': 'local-compiler', 'hostedProducer': False, 'engineExecuted': False,
              'runtimeQualified': False, 'releaseSigned': False}
PRODUCER_FILES = (
    'scripts/build-local-derived-engine.py', 'scripts/local-engine-compiler-readiness.py',
    'scripts/build-hosted-derived-engine.py', 'scripts/check-engine-source.py',
    'scripts/chromium-preview-inputs.json', 'engine/alcove/source-lock.json',
    *(f'engine/alcove/patches/{name}' for name in HOSTED.PATCHES),
)
SYSTEM_PATH = '/usr/bin:/bin:/usr/sbin:/sbin'
GAME = 'components/neterror/resources/game/game.html'
SISO = 'third_party/siso/cipd/siso'


class StageInterrupted(BuildError):
    pass


@contextmanager
def workspace_lock(root, *, create):
    try:
        if create:
            root.mkdir(mode=0o700)
        metadata = root.lstat()
        require(stat.S_ISDIR(metadata.st_mode) and metadata.st_uid == os.geteuid()
                and stat.S_IMODE(metadata.st_mode) == 0o700 and root.resolve() == root,
                'Require the original canonical 0700 workspace owned by this user')
        handle = os.open(root / 'local-compiler.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    except OSError as error:
        raise BuildError(f'Cannot open the owned workspace: {error}') from error
    with os.fdopen(handle, 'rb') as lock:
        metadata = os.fstat(lock.fileno())
        require(stat.S_ISREG(metadata.st_mode) and metadata.st_uid == os.geteuid(),
                'The workspace lock must be an owned regular file')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise BuildError('Another local compiler invocation owns this workspace') from error
        yield


def write_receipt(path, value):
    partial = path.with_suffix('.tmp')
    with partial.open('w') as stream:
        json.dump(value, stream, indent=2, sort_keys=True)
        stream.write('\n')
        stream.flush()
        os.fsync(stream.fileno())
    partial.replace(path)
    directory = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def file_seal(root, trees, excluded=(), content_only=()):
    """Same-volume change detection. Keep original inodes and times, too."""
    excluded, content_only = set(excluded), set(content_only)
    result = hashlib.sha256()
    count = 0
    pending = list(reversed(trees))
    while pending:
        path = pending.pop()
        if path in excluded or path.name == '.git':
            continue
        metadata = path.lstat()
        entry = [path.relative_to(root).as_posix(), metadata.st_mode]
        if stat.S_ISDIR(metadata.st_mode):
            pending.extend(sorted(path.iterdir(), reverse=True))
        elif stat.S_ISLNK(metadata.st_mode):
            entry.append(os.readlink(path))
        elif stat.S_ISREG(metadata.st_mode):
            if path in content_only:
                entry.append(digest(path))
            else:
                entry.extend((metadata.st_dev, metadata.st_ino, metadata.st_size,
                              metadata.st_mtime_ns, metadata.st_ctime_ns))
        else:
            raise BuildError(f'Unsupported local build input type: {path}')
        result.update(json.dumps(entry, ensure_ascii=True).encode() + b'\n')
        count += 1
    return {'sha256': result.hexdigest(), 'entries': count}


def refreshed_inputs(src, ardia, profile):
    """Check the wrapper's mirrored sources before sealing their bytes.

    engine/chromium/apply.sh rsyncs this subtree on every incremental build.
    The build also refreshes the PGO file's metadata. Both still contribute
    their exact paths, modes and SHA-256 digests to every source seal.
    """
    def inventory(root):
        require(root.resolve(strict=True) == root and root.is_dir(), 'Invalid Chromium mirror root')
        files = {}
        for path in root.rglob('*'):
            mode = path.lstat().st_mode
            if stat.S_ISDIR(mode):
                continue
            require(stat.S_ISREG(mode), f'Unexpected mirrored source type: {path}')
            files[path.relative_to(root)] = digest(path)
        return files

    relative = Path('chrome/browser/ardia')
    mirrored = src / relative
    originals = inventory(ardia / 'engine/chromium/src' / relative)
    require(originals and inventory(mirrored) == originals, 'Chromium mirror differs from derived Ardia source')
    require(profile.resolve(strict=True) == profile and profile.is_file(), 'Invalid PGO input type')
    return {src / GAME, profile, *(mirrored / name for name in originals)}


def observe_compiler_session(leader):
    # Popen created this session via setsid(). WNOWAIT reserves the owner PID
    # while we census it. Siso's Setpgid children keep this same session ID.
    witness = {'sessionID': leader, 'quiescent': False, 'emptyObservations': 0}
    try:
        for _ in range(2):
            result = subprocess.run(('/bin/ps', '-U', str(os.getuid()), '-o', 'pid=', '-o', 'state='),
                                    env=READINESS.SYSTEM_ENV, capture_output=True, text=True, timeout=3, check=False)
            if result.returncode != 0 or result.stderr:
                raise ValueError('Cannot enumerate owned process state')
            members = []
            visible = set()
            for row in result.stdout.splitlines():
                pid, status = row.split()
                pid = int(pid)
                if pid <= 0 or not status.isascii() or not status[0].isalpha():
                    raise ValueError('Unrecognized process census format')
                visible.add(pid)
                if pid == leader or status.startswith('Z'):
                    continue
                try:
                    if os.getsid(pid) == leader:
                        members.append(pid)
                except ProcessLookupError:
                    continue
            if os.getpid() not in visible or leader not in visible:
                raise ValueError('Process census did not include the controller and reserved leader')
            if members:
                witness['liveMemberPIDs'] = sorted(members)
                return witness
            witness['emptyObservations'] += 1
            if witness['emptyObservations'] == 1:
                time.sleep(0.1)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        witness['observationFailure'] = str(error)
        return witness
    witness['quiescent'] = True
    return witness


def permit_phase(phase, state, inputs, proof):
    expected = {
        'build': ('prepared',), 'resume': ('build-interrupted', 'build-failed'),
        'probe-resume': ('prepared', 'build-interrupted', 'build-failed'),
        'package': ('compiled', 'package-failed'),
    }
    require(state.get('phase') in expected[phase], f'Cannot {phase} from state {state.get("phase")}')
    require(state.get('inputs') == inputs, 'Prepared source, paths or toolchain changed')
    if phase == 'resume':
        require(state.get('checkpoint') and (state.get('ownedCompilerSession') or {}).get('quiescent') is True
                and proof and proof.get('inputs') == inputs
                and proof.get('reusedUnchangedObject') is True and proof.get('rebuiltChangedInput') is True,
                'Resume needs an intact checkpoint and reuse evidence from the same installed Siso')


def compatible_package_retry(compiler, packager):
    # A full rebuild for a source archive bound would waste the linked image.
    # Only the old packaging drivers may differ. Both producers remain recorded.
    old = compiler['filesSHA256']
    new = packager['filesSHA256']
    previous = {
        'scripts/build-hosted-derived-engine.py': '590046414711d3b80462f4d473c5962590aaa45ef2047da56eff985bfba6c694',
        'scripts/build-local-derived-engine.py': '1d20a2461f482628dded74c8ad318a6e9acbe25b186414098393279159cf41a0',
    }
    return (set(old) == set(new) == set(PRODUCER_FILES)
            and old == new | previous
            and new['scripts/build-local-derived-engine.py'] == digest(Path(__file__))
            and new['scripts/build-hosted-derived-engine.py'] == 'd96d2eb3b927e93cee663095f408709c7e688a0a1f27b0564ec2ee2c794eb58e')


def reusable_framework(root, state, receipt_sha, packager):
    require(state['phase'] == 'package-failed' and re.fullmatch('[0-9a-f]{64}', receipt_sha),
            'Require a failed package and its reviewed receipt digest')
    attempt = Path(state['lastAttempt'])
    report = attempt / 'evidence/build.json'
    require(attempt.parent == root / 'receipts' and attempt.name.endswith('-package')
            and report.resolve(strict=True) == report and report.is_file() and report.stat().st_size <= 2 << 20,
            'Require a previous package receipt inside this workspace')
    raw = report.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == receipt_sha, 'Failed package receipt changed')
    failed = json.loads(raw)
    binding = {key: state[key] for key in ('preparedReceiptSHA256', 'compiledReceiptSHA256', 'linkedOutput')}
    binding['ardia'] = state['inputs']['source']['ardia']
    require(failed['status'] == 'failed' and failed['phase'] == 'package' and failed['provenance'] == PROVENANCE
            and failed['failure'] == 'Missing or oversized evidence: derived-ardia-source.tar.gz'
            and failed['failedDuring'] == 'archive-derived-ardia-source' and failed['workspace'] == str(root)
            and failed['localBuildBinding'] == binding and failed['inputs'] == state['inputs']
            and failed['producer'] == state['inputs']['producer']
            and compatible_package_retry(failed['producer'], packager),
            'Failed package does not match this compiler or packaging change')
    archive = attempt / 'derived-framework.tar.xz'
    pin = failed['publishedArchive']
    require(archive.resolve(strict=True) == archive and archive.is_file() and pin['file'] == archive.name
            and 0 < archive.stat().st_size == pin['bytes'] <= HOSTED.MAX_FRAMEWORK_BYTES
            and digest(archive) == pin['sha256'], 'Previous framework archive changed')
    return archive, pin


class LocalBuilder(HOSTED.Builder):
    def __init__(self, root, evidence, phase, developer, runtime, deadline=None):
        self.developer = developer
        self.deadline = deadline
        self.stop = None
        self.launcher_group_finished = True
        self.compiler_session = None
        self.reuse_archive = None
        self.local_runtime = runtime
        self.workspace = root
        evidence.mkdir(mode=0o700)
        super().__init__(root, evidence, phase)
        self.env.update(PATH=SYSTEM_PATH, DEVELOPER_DIR=str(developer), PYTHONNOUSERSITE='1',
                        CIPD_CACHE_DIR=str(root / 'cache/cipd'), VPYTHON_VIRTUALENV_ROOT=str(root / 'cache/vpython'))

    def save(self):
        self.record.pop('source', None)
        self.record.update(provenance=PROVENANCE, runtime=self.local_runtime, workspace=str(self.workspace))
        self.record['operationalBudget']['deadlineSeconds'] = self.deadline
        super().save()

    def validate_budget(self):
        if self.stop is not None:
            raise StageInterrupted(f'Local compiler stopped by signal {self.stop}')
        usage = self.resources()
        if self.deadline is not None and usage['elapsedSeconds'] >= self.deadline:
            raise StageInterrupted('Local compiler reached its explicitly requested wall deadline')
        require(usage['freeBytes'] >= HOSTED.DISK_RESERVE, 'Local compiler reached the disk reserve')

    def run(self, name, args, cwd=None, locked=False, timeout=None):
        argv = list(map(str, args))
        if name == 'package-derived-framework' and self.reuse_archive:
            archive, pin = self.reuse_archive
            destination = self.root / 'derived-framework.tar.xz'
            require(not os.path.lexists(destination), 'Require fresh archive destination')
            self.reuse_archive = None
            self.run(name, ('/bin/cp', archive, destination))
            require(destination.stat().st_size == pin['bytes'] and digest(destination) == pin['sha256'],
                    'Reused framework bytes changed during copy')
            return
        if name == 'archive-derived-ardia-source':
            expected = self.record['inputs']['source']['ardia']
            require(cwd == self.ardia and argv[-1] == 'HEAD' and self.ardia_identity() == expected,
                    'Derived Ardia commit or tree changed before the corresponding source archive')
            argv[-1] = expected['commit']
        if locked:
            argv = [str(self.ardia / 'scripts/agent/locked'), 'chromium', '--wait', '10', '--', *argv]
        self.validate_budget()
        entry = {'stage': name, 'command': argv, 'started': self.resources(), 'log': name + '.log'}
        self.record['status'] = name
        self.record['steps'].append(entry)
        self.save()
        print(f'{name}: {entry["started"]}', flush=True)
        prefix, tail = bytearray(), bytearray()
        total = 0
        drained = False
        process = None
        self.launcher_group_finished = False
        observe_session = name in ('05-build-framework', 'probe-interrupt')
        if observe_session:
            self.compiler_session = None
        try:
            with selectors.DefaultSelector() as reader:
                process = subprocess.Popen(argv, cwd=cwd, env=self.env, stdin=subprocess.DEVNULL,
                                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
                reader.register(process.stdout, selectors.EVENT_READ)

                def exited():
                    return os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT)

                def reap():
                    require(exited() is not None and drained, 'Cannot prove launcher group exit and log EOF')
                    if observe_session:
                        self.compiler_session = observe_compiler_session(process.pid)
                        entry['ownedCompilerSession'] = self.compiler_session
                    entry['exit'] = process.wait(timeout=1)
                    self.launcher_group_finished = True

                def read_output(wait):
                    nonlocal total, drained
                    if not reader.get_map():
                        time.sleep(wait)
                        return
                    for key, _ in reader.select(wait):
                        data = os.read(key.fd, 65536)
                        if not data:
                            drained = True
                            reader.unregister(key.fileobj)
                        total += len(data)
                        prefix.extend(data[:max(0, 64 * 1024 - len(prefix))])
                        tail.extend(data)
                        del tail[:max(0, len(tail) - HOSTED.MAX_STAGE_LOG)]

                def stop_group(sig):
                    try:
                        os.killpg(process.pid, sig)
                        return 'sent'
                    except ProcessLookupError:
                        return 'absent'
                    except PermissionError:
                        if not (exited() and drained):
                            raise
                        return 'refused-after-leader-exit-and-log-eof'

                step_start = last_report = time.monotonic()
                leader_exit = None
                try:
                    while not (exited() and drained):
                        read_output(0.25)
                        now = time.monotonic()
                        self.validate_budget()
                        if timeout is not None and now - step_start >= timeout:
                            raise StageInterrupted(f'{name} reached its {timeout}s stage timeout')
                        if exited() and leader_exit is None:
                            leader_exit = now
                        require(leader_exit is None or now - leader_exit < 10,
                                f'{name} exited while a descendant still held its log')
                        if now - last_report >= 30:
                            entry['lastProgress'] = self.resources() | {'logBytesSeen': total}
                            (self.evidence / entry['log']).write_bytes(tail)
                            self.save()
                            if name == '05-build-framework':
                                print(f'{name}: {entry["lastProgress"]}', flush=True)
                            last_report = now
                    # Reserve the original PID until any lingering group member has been terminated.
                    entry['groupKill'] = stop_group(signal.SIGKILL)
                except BaseException:
                    try:
                        entry['groupTerm'] = stop_group(signal.SIGTERM)
                        grace = time.monotonic() + (30 if observe_session else 3)
                        while not (exited() and drained) and time.monotonic() < grace:
                            read_output(0.1)
                    finally:
                        entry['groupKill'] = stop_group(signal.SIGKILL)
                        limit = time.monotonic() + 5
                        while not (exited() and drained) and time.monotonic() < limit:
                            read_output(0.1)
                        reap()
                    raise
                reap()
                require(entry['exit'] == 0, f'{name} exited {entry["exit"]}')
                if observe_session:
                    require(self.compiler_session['quiescent'], 'Cannot prove the owned compiler session is quiescent')
        except BaseException as error:
            entry.update(failure=str(error), interrupted=isinstance(error, StageInterrupted))
            raise
        finally:
            if process is not None:
                process.stdout.close()
            entry.update(finished=self.resources(), logBytesSeen=total, retainedLogBytes=len(tail), logDrained=drained)
            (self.evidence / entry['log']).write_bytes(tail)
            if prefix:
                entry['startLog'] = name + '-start.log'
                (self.evidence / entry['startLog']).write_bytes(prefix)
            self.save()

    def metal(self):
        metal = self.evidence / 'owned-metal'
        metal.mkdir()
        (metal / 'shader.metal').write_text('#include <metal_stdlib>\nusing namespace metal;\n'
            'kernel void alcove_preflight(device uint *p [[buffer(0)]], uint n [[thread_position_in_grid]]) { if (n==0) p[0]=1; }\n')
        self.run('preflight-angle-metal', ('/usr/bin/xcrun', '--sdk', 'macosx', 'metal', '-c',
                 '--std=macos-metal2.1', '-mmacosx-version-min=10.14', 'shader.metal', '-o', 'shader.air'),
                 cwd=metal, timeout=45)
        self.run('preflight-angle-metallib', ('/usr/bin/xcrun', '--sdk', 'macosx', 'metallib',
                 'shader.air', '-o', 'shader.metallib'), cwd=metal, timeout=45)
        library = metal / 'shader.metallib'
        with library.open('rb') as stream:
            require(stream.read(4) == b'MTLB' and library.stat().st_size <= 1 << 20,
                    'Owned Metal probe did not link the expected Metal library')
        self.record['metalProbe'] = {'bytes': library.stat().st_size, 'sha256': digest(library)}
        self.save()

    def bind_build_environment(self):
        self.env.update(AC_CHROMIUM_BUILD=str(self.build), CHROMIUM_SRC=str(self.src), AC_REPO=str(self.ardia),
                        AC_LOCK_ROOT=str(self.root / 'locks'), AC_SERIES_BASE=str(self.build / 'series-base'),
                        AC_TARGET_OS='mac', AC_TARGET_CPU='arm64', PATH=str(self.depot) + os.pathsep + SYSTEM_PATH)

    def producer_identity(self):
        commit = self.quick(HOSTED.GIT, 'rev-parse', 'HEAD', cwd=REPO)
        require(re.fullmatch(r'[0-9a-f]{40}', commit), 'Invalid local producer commit')
        files = {}
        for name in PRODUCER_FILES:
            path = REPO / name
            tracked = self.quick(HOSTED.GIT, 'rev-parse', f'{commit}:{name}', cwd=REPO)
            observed = self.quick(HOSTED.GIT, 'hash-object', '--no-filters', str(path), cwd=REPO)
            require(path.resolve(strict=True) == path and observed == tracked, f'Producer input differs from {commit}: {name}')
            files[name] = digest(path)
        return {'commit': commit, 'filesSHA256': files}

    def tool_identity(self):
        runtime = self.record['runtime']
        volume = self.quick('/bin/df', '-P', str(self.root)).splitlines()[-1].split(None, 5)
        require(len(volume) == 6 and volume[5].startswith('/'), 'Cannot determine persistent workspace filesystem')
        filesystem = plistlib.loads(self.quick('/usr/sbin/diskutil', 'info', '-plist', volume[5]).encode())
        require(filesystem.get('FilesystemType') == 'apfs', 'Persistent compiler workspace must be on APFS')
        tools = {'xcodebuild': self.developer / 'usr/bin/xcodebuild', 'python': Path(sys.executable),
                 'sdkSettings': Path(runtime['selectedSDKPath']['stdout']) / 'SDKSettings.json'}
        for name in ('metal', 'metallib'):
            tools[name] = Path(runtime[name]['stdout'])
        for name in ('clang', 'ld'):
            tools[name] = Path(self.quick('/usr/bin/xcrun', '--sdk', 'macosx', '--find', name))
        return {'developer': str(self.developer), 'xcode': runtime['selectedXcode']['stdout'],
                'sdkPath': runtime['selectedSDKPath']['stdout'], 'macOS': runtime['macOS']['stdout'],
                'mount': volume[5], 'device': self.root.stat().st_dev, 'workspace': str(self.root),
                'tools': {name: {'path': str(path.resolve(strict=True)), 'sha256': digest(path)}
                          for name, path in tools.items()}}

    def ardia_identity(self):
        commit, tree = self.quick(HOSTED.GIT, 'rev-parse', 'HEAD', 'HEAD^{tree}', cwd=self.ardia).splitlines()
        require(all(re.fullmatch(r'[0-9a-f]{40}', value) for value in (commit, tree)),
                'Invalid derived Ardia commit or tree')
        return {'commit': commit, 'tree': tree}

    def input_seal(self):
        self.check_chromium_source()
        self.check_depot_checkout()
        profile = self.src / 'chrome/build/pgo_profiles' / HOSTED.PGO
        require(profile.stat().st_size == HOSTED.PGO_DECODED_BYTES and digest(profile) == HOSTED.PGO_DECODED_SHA256,
                'The prepared ARM64 PGO input differs from the locked decoded profile')
        dependencies = json.loads((self.root / 'dependency-revisions.json').read_text())
        for name, item in dependencies.items():
            revision = item['rev']
            if revision:
                path = self.checkout / name
                require(path.resolve(strict=True).is_relative_to(self.src)
                        and self.quick(HOSTED.GIT, 'rev-parse', 'HEAD', cwd=path) == revision,
                        f'Chromium subdependency revision changed: {name}')
        return {'ardia': self.ardia_identity(), 'files': file_seal(self.root, (self.checkout, self.ardia, self.depot, self.build / 'helium',
                                               self.build / 'helium-macos', self.build / 'series-base'),
                                  (self.src / 'out',), refreshed_inputs(self.src, self.ardia, profile)),
                'dependencyRevisionsSHA256': digest(self.root / 'dependency-revisions.json'),
                'cipdInventorySHA256': digest(self.root / 'cipd-installed.json'),
                'installedToolSHA256': {name: digest(self.src / name) for name in
                                        (SISO, 'third_party/llvm-build/Release+Asserts/bin/clang')},
                'outArgsSHA256': digest(self.out / 'args.gn'),
                'otherPinnedInputsSHA256': {name: digest(self.root / name)
                                            for name in (HOSTED.SOURCE_ARCHIVE, *(value[4] for value in HOSTED.HELIUM))}}

    def output_seal(self):
        require(self.out.resolve(strict=True) == self.out, 'Release output path moved')
        return file_seal(self.root, (self.out,))


def prove_siso_reuse(builder):
    probe = builder.evidence / 'siso-probe'
    probe.mkdir()
    # The initial target must finish a real tiny object before the next rule
    # stalls. The two follow-up invocations use the same probe directory.
    (probe / '.gn').touch()
    (probe / 'probe.c').write_text('int probe(void) { return 11; }\n')
    (probe / 'build.ninja').write_text(
        'rule cc\n  command = /usr/bin/xcrun --sdk macosx clang -c $in -o $out\n'
        'rule hold\n  command = /bin/sleep 120\n'
        'build probe.o: cc probe.c\nbuild hold: hold | probe.o\n'
    )
    argv = (builder.src / SISO, 'ninja', '--offline', '-C', probe, '-local_jobs=2')
    try:
        builder.run('probe-interrupt', (*argv, 'hold'), cwd=probe, timeout=20)
    except StageInterrupted:
        require(builder.stop is None and builder.launcher_group_finished and builder.compiler_session
                and builder.compiler_session['quiescent'] and (probe / 'probe.o').is_file(),
                'Controlled Siso interruption did not establish quiescence and retain a completed object')
    else:
        raise BuildError('Controlled Siso probe did not stop at its deadline')
    object_file = probe / 'probe.o'
    before = (digest(object_file), object_file.stat().st_ino, object_file.stat().st_mtime_ns)
    builder.run('probe-unchanged', (*argv, 'probe.o'), cwd=probe, timeout=45)
    unchanged = (digest(object_file), object_file.stat().st_ino, object_file.stat().st_mtime_ns)
    require(before == unchanged, 'Siso rewrote an unchanged object')
    (probe / 'probe.c').write_text('int probe(void) { return 19; }\n')
    builder.run('probe-changed', (*argv, 'probe.o'), cwd=probe, timeout=45)
    changed = digest(object_file)
    require(changed != before[0], 'Siso reused the stale object after its source changed')
    return {'reusedUnchangedObject': True, 'rebuiltChangedInput': True, 'sisoSHA256': digest(builder.src / SISO),
            'originalObjectSHA256': before[0], 'changedObjectSHA256': changed, 'evidence': str(builder.evidence)}


def preflight_metal(root, developer, runtime, deadline):
    # Keep even a failed small probe and its logs beside the requested target.
    scratch = Path(tempfile.mkdtemp(prefix='alcove-local-metal-preflight-', dir=root.parent))
    builder = LocalBuilder(scratch, scratch / 'evidence', 'preflight', developer, runtime, deadline)
    try:
        builder.metal()
    except (BuildError, OSError, subprocess.SubprocessError) as error:
        builder.record.update(status='failed', failure=str(error))
        builder.save()
        raise BuildError(f'{error}. Metal preflight evidence: {builder.evidence}') from error
    builder.record['status'] = 'metal-qualified'
    builder.save()
    return builder.evidence


def checked_receipt(directory, state, phase):
    evidence = Path(state[phase + 'Receipt'])
    report = evidence / 'build.json'
    require(evidence.resolve(strict=True) == evidence and evidence.is_relative_to(directory)
            and digest(report) == state[phase + 'ReceiptSHA256'], f'{phase} receipt changed')
    record = json.loads(report.read_text())
    require(record.get('provenance') == PROVENANCE and record.get('status') == phase,
            f'{phase} receipt lacks the expected local stage')
    return evidence


def run_phase(args, root, developer, runtime, metal_evidence=None):
    state_path = root / STATE
    state = {} if args.phase == 'prepare' else json.loads(state_path.read_text())
    receipts = root / 'receipts'
    receipts.mkdir(exist_ok=True)
    attempt = receipts / f'{time.time_ns()}-{args.phase}'
    attempt.mkdir()
    builder = LocalBuilder(root, attempt / 'evidence', args.phase, developer, runtime, args.deadline_seconds)

    def interrupt(sig, _frame):
        builder.stop = sig

    original = {sig: signal.signal(sig, interrupt) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        producer = builder.producer_identity()
        toolchain = builder.tool_identity()
        retry = getattr(args, 'retry_package_receipt_sha256', None)
        if retry is not None:
            require(args.phase == 'package', 'Framework reuse is limited to packaging')
            builder.reuse_archive = reusable_framework(root, state, retry, producer)
            builder.record.update(packageProducer=producer, previousPackageReceiptSHA256=retry)
            producer = state['inputs']['producer']
        builder.record.update(producer=producer, toolchain=toolchain)
        if args.phase == 'prepare':
            require(metal_evidence is not None, 'Fresh preparation needs the successful separate Metal probe')
            report = json.loads((metal_evidence / 'build.json').read_text())
            library = metal_evidence / 'owned-metal/shader.metallib'
            require(report.get('status') == 'metal-qualified' and report.get('runtime') == runtime
                    and report.get('metalProbe') == {'bytes': library.stat().st_size, 'sha256': digest(library)},
                    'Separate Metal proof changed')
            builder.record['metalPreflight'] = {'evidence': str(metal_evidence),
                                                'receiptSHA256': digest(metal_evidence / 'build.json'),
                                                'probe': report['metalProbe']}
            builder.save()
            require(shutil.disk_usage(root).free >= HOSTED.INITIAL_FREE, 'Fresh checkout needs 64 GiB free')
            manifest, lock = HOSTED.package_manifest(REPO)
            builder.acquire(manifest)
            builder.patch(lock)
            builder.bootstrap_depot_python()
            builder.sync()
            builder.record['depotPython']['gnVersion'] = builder.quick(str(builder.depot / 'gn'), '--version', cwd=builder.src)
            builder.generate()
            # The unchanged incremental wrapper runs this deterministic generator again.
            builder.run('prepare-offline-page', ('python3', builder.ardia / 'apps/browser/assets/offline-game-pipeline/inline.py',
                         builder.src / GAME), cwd=builder.ardia, locked=True, timeout=120)
            inputs = {'producer': producer, 'toolchain': toolchain, 'source': builder.input_seal()}
            require(inputs['source']['ardia'] == {field: builder.record['derivedSource'][field] for field in ('commit', 'tree')},
                    'Prepared Ardia checkout differs from the reconstructed commit and tree')
            require(builder.producer_identity() == producer and builder.tool_identity() == toolchain,
                    'Producer or compiler changed during preparation')
            builder.record['status'] = 'prepared'
            builder.save()
            state = {'provenance': PROVENANCE, 'phase': 'prepared', 'inputs': inputs, 'preparedReceipt': str(builder.evidence),
                     'preparedReceiptSHA256': digest(builder.evidence / 'build.json'), 'preparedOutput': builder.output_seal()}
            write_receipt(state_path, state)
            return
        require(state.get('provenance') == PROVENANCE, 'This workspace has no local compiler provenance')
        prepared = checked_receipt(receipts, state, 'prepared')
        derived = json.loads((prepared / 'build.json').read_text())['derivedSource']
        require(state['inputs']['source']['ardia'] == {field: derived[field] for field in ('commit', 'tree')},
                'Workspace Ardia source differs from the authenticated prepared receipt')
        builder.record['derivedSource'] = derived
        builder.bind_build_environment()
        inputs = {'producer': producer, 'toolchain': toolchain, 'source': builder.input_seal()}
        permit_phase(args.phase, state, inputs, state.get('reuseProof'))
        builder.record.update(preparedReceipt=state['preparedReceipt'], preparedReceiptSHA256=state['preparedReceiptSHA256'],
                              inputs=inputs)
        builder.save()
        if args.phase == 'probe-resume':
            state['reuseProof'] = prove_siso_reuse(builder) | {'inputs': inputs}
        elif args.phase == 'package':
            require(builder.output_seal() == state['linkedOutput'], 'Linked output changed before packaging')
            compiled = checked_receipt(receipts, state, 'compiled')
            binding = {field: state[field] for field in ('preparedReceiptSHA256', 'compiledReceiptSHA256', 'linkedOutput')}
            binding['ardia'] = inputs['source']['ardia']
            builder.record['localBuildBinding'] = binding
            # Archive into new attempt scratch. The shared verifier reads the exact original output and checkout.
            for name in ('gclient-config.txt', 'dependency-revisions.json', 'cipd-installed.json', 'args.gn'):
                builder.retain(prepared / name, builder.evidence / name)
            builder.retain(root / HOSTED.SOURCE_ARCHIVE, attempt / HOSTED.SOURCE_ARCHIVE, 8 * 1024 * 1024)
            builder.root = attempt
            try:
                builder.archive()
                bundle = attempt / 'alcove-engine-source-build-bundle'
                if retry is not None:
                    require(builder.producer_identity() == builder.record['packageProducer'],
                            'Packaging scripts changed during retry')
                source_archive = bundle / 'source/derived-ardia-source.tar.gz'
                with gzip.open(source_archive, 'rb') as archive:
                    commit = builder.quick(HOSTED.GIT, 'get-tar-commit-id', stdin=archive.read(4096))
                require(commit == binding['ardia']['commit'], 'Packaged corresponding source commit changed')
                binding['sourceArchiveSHA256'] = digest(source_archive)
                builder.record['localBuildBinding'] = binding
                builder.save()
            except (BuildError, OSError, subprocess.SubprocessError, ValueError, KeyError, tarfile.TarError):
                if retry is None:
                    state.update(phase='package-failed', lastAttempt=str(attempt))
                else:
                    state['failedRetry'] = str(attempt)
                write_receipt(state_path, state)
                raise
            documents = bundle / 'local-provenance'
            documents.mkdir()
            for phase, source in (('prepared', prepared), ('compiled', compiled)):
                builder.retain(source / 'build.json', documents / (phase + '.json'))
            write_receipt(documents / 'binding.json', {'provenance': PROVENANCE} | binding)
            state.update(phase='linked-and-packaged', bundle=str(bundle))
        else:
            expected_output = state['checkpoint'] if args.phase == 'resume' else state['preparedOutput']
            require(builder.output_seal() == expected_output, 'Compiler output changed outside the last recorded invocation')
            state.update(phase='building', lastAttempt=str(attempt))
            write_receipt(state_path, state)
            try:
                builder.compile_framework()
            except (BuildError, OSError, subprocess.SubprocessError) as error:
                state['ownedCompilerSession'] = builder.compiler_session
                state.pop('checkpoint', None)
                if (builder.launcher_group_finished and builder.compiler_session
                        and builder.compiler_session['quiescent'] and (builder.out / '.siso_deps').is_file()):
                    state.update(phase='build-interrupted' if isinstance(error, StageInterrupted) else 'build-failed',
                                 checkpoint=builder.output_seal())
                else:
                    state['phase'] = 'build-unsettled'
                write_receipt(state_path, state)
                raise
            require(builder.input_seal() == inputs['source'] and builder.producer_identity() == producer
                    and builder.tool_identity() == toolchain, 'Compile changed a prepared input')
            builder.record['status'] = 'compiled'
            builder.save()
            state.update(phase='compiled', linkedOutput=builder.output_seal(),
                         compiledReceipt=str(builder.evidence), compiledReceiptSHA256=digest(builder.evidence / 'build.json'))
        write_receipt(state_path, state)
    except (BuildError, OSError, subprocess.SubprocessError, ValueError, KeyError, tarfile.TarError) as error:
        builder.record.update(status='failed', failedDuring=builder.record['status'], failure=str(error))
        builder.save()
        raise
    finally:
        for sig, handler in original.items():
            signal.signal(sig, handler)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=('prepare', 'probe-resume', 'build', 'resume', 'package'))
    parser.add_argument('--workspace', required=True, type=Path)
    parser.add_argument('--developer-dir', type=Path, default=READINESS.DEFAULT_DEVELOPER_DIR)
    parser.add_argument('--deadline-seconds', type=int, help='Optional elapsed limit for this invocation')
    parser.add_argument('--retry-package-receipt-sha256', help='Reuse a reviewed framework after the source archive size failure')
    args = parser.parse_args(argv)
    if args.deadline_seconds is not None and args.deadline_seconds <= 0:
        parser.error('--deadline-seconds must be positive')
    try:
        root = args.workspace.absolute()
        require(root.parent.resolve(strict=True) == root.parent and not root.is_relative_to(REPO),
                'Use a canonical workspace outside the Alcove repository')
        developer = args.developer_dir.resolve(strict=False)
        initial = args.phase == 'prepare'
        runtime = READINESS.inspect(root.parent if initial else root, developer,
                                    minimum_free=HOSTED.INITIAL_FREE if initial else HOSTED.DISK_RESERVE)
        if runtime['reasons']:
            print(json.dumps(runtime, indent=2, sort_keys=True), file=sys.stderr)
            return 78
        old_mask = os.umask(0o077)
        try:
            metal_evidence = None
            if initial:
                require(not os.path.lexists(root), 'Preparation requires a new workspace')
                metal_evidence = preflight_metal(root, developer, runtime, args.deadline_seconds)
            with workspace_lock(root, create=initial):
                run_phase(args, root, developer, runtime, metal_evidence)
        finally:
            os.umask(old_mask)
    except (BuildError, OSError, subprocess.SubprocessError, ValueError, KeyError, tarfile.TarError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
