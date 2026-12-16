"""Check encoded inputs and fixture staging without AppKit, the SDK or sockets."""
import argparse
import base64
from copy import deepcopy
from difflib import unified_diff
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from unittest.mock import patch


HERE = Path(__file__).resolve().parent


def script(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


packager = script('fixture_packager', 'prepare-quick-fixture.py')
runner = script('fixture_runner', 'run-quick-fixture.py')
loopback = script('fixture_http_content', 'loopback_quick_fixture.py')
fixture_sha = packager.digest(HERE / 'DerivedChromiumQuickNativeChecks.swift')
real_run = subprocess.run


def sha(data):
    return hashlib.sha256(data).hexdigest()


def write(root, name, data):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def sample_overlay(root):
    base = root / 'sample-base'
    changes = {}
    parts = []
    for index in range(8):
        name = f'Sources/Browser/Test{index}.swift'
        before = '' if index == 7 else f'let oldValue = {index}\n'
        after = f'let newValue = {index}\n'
        changes[name] = {'beforeSHA256': sha(before.encode()) if before else None, 'afterSHA256': sha(after.encode())}
        parts.append(f'diff --git a/{name} b/{name}\n')
        if before:
            write(base, name, before.encode())
        else:
            parts.append('new file mode 100644\n')
        parts.extend(unified_diff(before.splitlines(keepends=True), after.splitlines(keepends=True),
                                  fromfile='a/' + name if before else '/dev/null', tofile='b/' + name))
    delta = ''.join(parts).encode()
    encoded = write(root, 'sample.patch.b64', base64.encodebytes(delta))
    mapping = write(root, 'sample-map.json', json.dumps({'patchSHA256': sha(delta), 'changes': changes}).encode())
    return base, dict(RECOVERY_DATA=encoded, RECOVERY_MAP=mapping, RECOVERY_SHA=sha(delta), RECOVERY_MAP_SHA=packager.digest(mapping))


def apply_with_no_op(command, **opts):
    if 'apply' in command:
        return subprocess.CompletedProcess(command, 0)
    return real_run(command, **opts)


def refused(operation, message):
    try:
        operation()
    except ValueError as error:
        assert message in str(error), error
    else:
        raise AssertionError('Expected fixture input refusal')


def check_staging():
    delta, overlay = packager.checked_recovery()
    assert set(re.findall(rb'^diff --git a/([^ ]+) b/', delta, flags=re.M)) == {name.encode() for name in overlay['changes']}
    assert fixture_sha == '94516a53497f8cd951bcbee9260c70d158fdfdc6e4242879d91063143390f605'
    assert packager.digest(HERE / 'QuickFixtureLaunchLocation.swift') == packager.LAUNCH_LOCATION_SHA
    with tempfile.TemporaryDirectory(prefix='quick-fixture-offline-') as directory:
        parent = Path(directory)
        subprocess.run(['/usr/bin/git', 'init', '--quiet', '--template='], cwd=parent, env=packager.GIT_ENV, check=True)
        base, sample = sample_overlay(parent)
        with patch.multiple(packager, **sample):
            nested = parent / 'within-checkout'
            source = nested / 'source'
            shutil.copytree(base, source)
            entry = packager.stage_fixture(source, nested, fixture_sha)
            assert (parent / '.git').is_dir() and not (source / '.git').exists()
            assert packager.digest(entry) == fixture_sha and (source / 'Sources/Browser/Test7.swift').is_file()
            assert packager.digest(entry.with_name('QuickFixtureLaunchLocation.swift')) == packager.LAUNCH_LOCATION_SHA

            damaged = parent / 'dirty-base'
            source = damaged / 'source'
            shutil.copytree(base, source)
            write(source, 'Sources/Browser/Test0.swift', b'damaged\n')
            refused(lambda: packager.stage_fixture(source, damaged, fixture_sha), 'reviewed overlay base')

            ignored = parent / 'pretend-apply'
            source = ignored / 'source'
            shutil.copytree(base, source)
            with patch.object(packager.subprocess, 'run', side_effect=apply_with_no_op):
                refused(lambda: packager.stage_fixture(source, ignored, fixture_sha),
                        'does not match the reviewed recovery source')

            def git_with_new_file(command, **_options):
                if 'ls-tree' in command:
                    return b'100644 blob witness\tSources/Browser/Test7.swift\x00'
                return (base / command[-1].split(':', 1)[1]).read_bytes()

            with patch.object(subprocess, 'check_output', side_effect=git_with_new_file):
                refused(lambda: check_current_git(parent, '1' * 40), 'already contains the intended new file')

            sample['RECOVERY_DATA'].write_bytes(base64.encodebytes(b'changed input'))
            refused(packager.checked_recovery, 'reviewed SHA-256')


def check_current_git(repo, commit):
    assert re.fullmatch(r'[0-9a-f]{40}', commit), 'Use an exact Git commit'
    _, overlay = packager.checked_recovery()
    with tempfile.TemporaryDirectory(prefix='quick-fixture-actual-') as directory:
        root = Path(directory)
        source = root / 'source'
        for name, witness in overlay['changes'].items():
            if witness['beforeSHA256']:
                data = subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'show', f'{commit}:{name}'],
                    cwd=repo, env=packager.GIT_ENV, timeout=15)
                write(source, name, data)
            else:
                existing = subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'ls-tree', '-z', '--full-tree',
                    commit, '--', name], cwd=repo, env=packager.GIT_ENV, timeout=15)
                if existing:
                    raise ValueError('Selected Git commit already contains the intended new file: ' + name)
        packager.stage_fixture(source, root, fixture_sha)
    print('All eight exact reviewed recovery outputs apply to the selected Git inputs.')


def check_phase_accounting():
    urls = {'start': 'fixture-a', 'after-primary': 'fixture-b', 'rapid': 'fixture-c'}
    phase = {'pid': 42, 'childExit': 0, 'timedOut': False, 'report': {
        'phase': 'create', 'process': 42, 'quitRequested': True, 'assertions': ['criterion'] * 7,
        'ownedKeyDowns': len(urls['start']) + len(urls['after-primary']) + 4,
        'physicalCloses': ['owned-window'],
    }}
    assert runner.phase_accepted(phase, 'create', urls)
    for name, value in (('process', 43), ('ownedKeyDowns', 0), ('physicalCloses', []), ('failure', 'test refusal')):
        rejected = deepcopy(phase)
        rejected['report'][name] = value
        assert not runner.phase_accepted(rejected, 'create', urls), name
    assert not runner.phase_accepted(dict(phase, timedOut=True), 'create', urls)
    assert not runner.phase_accepted(dict(phase, childExit=1), 'create', urls)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, default=HERE.parents[2])
    parser.add_argument('--app-source-commit', help='Also dry-apply the real overlay to this exact source commit')
    options = parser.parse_args()
    check_staging()
    check_phase_accounting()
    loopback.check_pages()
    if options.app_source_commit:
        check_current_git(options.repo.resolve(strict=True), options.app_source_commit)
    print('Recovery bytes, nested staging, refusal cases and phase accounting passed offline.')


if __name__ == '__main__':
    main()
