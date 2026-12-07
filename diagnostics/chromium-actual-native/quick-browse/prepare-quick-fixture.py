#!/usr/bin/env python3
"""Link a separate diagnostic app from the approved derived Chromium framework."""
import argparse
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import platform
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent
EXECUTABLE = 'AlcoveChromiumQuickDiagnostic'
BUNDLE_ID = 'dev.openbrowser.chromium-derived-quick-diagnostic'
RECOVERY_SHA = '5d867f3c4e23fa62d288c1f63d95787a3e7791fd589c1b728450a77701d11298'
RECOVERY_MAP_SHA = '09b269784e539cacac058a269ce32afade31a84cecc588634d929efc15194299'
LAUNCH_LOCATION_SHA = '0801151e9459a4a96c5ae55407847157bdf08c799864b0200fba472daf767c0b'
RECOVERY_DATA = ROOT / 'fixtures/recovery.patch.b64'
RECOVERY_MAP = ROOT / 'fixtures/recovery-source-hashes.json'
GIT_ENV = dict((name, value) for name, value in os.environ.items() if not name.startswith('GIT_'))
GIT_ENV.update(GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    hash_value = hashlib.sha256()
    with path.open('rb') as file:
        for block in iter(lambda: file.read(1024 * 1024), b''):
            hash_value.update(block)
    return hash_value.hexdigest()


def load_packager(repo):
    spec = importlib.util.spec_from_file_location('alcove_ordinary_packager', repo / 'scripts/prepare-derived-chromium-preview.py')
    packager = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(packager)
    return packager


def checked_recovery():
    require(RECOVERY_DATA.stat().st_size <= 128000 and RECOVERY_MAP.stat().st_size <= 16000, 'Oversized recovery fixture')
    patch = base64.b64decode(b''.join(RECOVERY_DATA.read_bytes().splitlines()), validate=True)
    require(hashlib.sha256(patch).hexdigest() == RECOVERY_SHA, 'Recovery overlay differs from its reviewed SHA-256')
    mapping = RECOVERY_MAP.read_bytes()
    require(hashlib.sha256(mapping).hexdigest() == RECOVERY_MAP_SHA, 'Recovery source hash record differs from review')
    overlay = json.loads(mapping)
    require(overlay['patchSHA256'] == RECOVERY_SHA and len(overlay['changes']) == 8, 'Unexpected recovery overlay shape')
    return patch, overlay


def stage_fixture(source, work, fixture_hash):
    fixture = ROOT / 'DerivedChromiumQuickNativeChecks.swift'
    require(digest(fixture) == fixture_hash, 'Diagnostic entry differs from its reviewed SHA-256')
    patch_bytes, overlay = checked_recovery()
    for name, witness in overlay['changes'].items():
        path = source / name
        before = witness['beforeSHA256']
        require(not path.is_symlink() and (path.is_file() and digest(path) == before if before else not path.exists()),
                'App source does not match the reviewed overlay base: ' + name)
    checked = work / 'fixture'
    checked.mkdir()
    entry = checked / 'main.swift'
    shutil.copyfile(fixture, entry)
    require(digest(entry) == fixture_hash, 'Copied diagnostic entry differs')
    location = checked / 'QuickFixtureLaunchLocation.swift'
    shutil.copyfile(ROOT / location.name, location)
    require(digest(location) == LAUNCH_LOCATION_SHA, 'Diagnostic helper location code differs from review')
    patch = checked / 'recovery.patch'
    patch.write_bytes(patch_bytes)
    require(digest(patch) == RECOVERY_SHA, 'Copied recovery overlay differs')
    git = ['/usr/bin/git', '--no-replace-objects']
    # The enclosing checkout must never become Git's operative work tree.
    subprocess.run([*git, 'init', '--quiet', '--template='], cwd=source, env=GIT_ENV, check=True, timeout=20)
    subprocess.run([*git, 'apply', '--check', '--whitespace=error', str(patch)], cwd=source, env=GIT_ENV, check=True, timeout=20)
    subprocess.run([*git, 'apply', '--whitespace=error', str(patch)], cwd=source, env=GIT_ENV, check=True, timeout=20)
    shutil.rmtree(source / '.git')
    for name, witness in overlay['changes'].items():
        path = source / name
        require(path.is_file() and not path.is_symlink() and digest(path) == witness['afterSHA256'],
                'Applied file does not match the reviewed recovery source: ' + name)
    return entry


def package(options):
    require(platform.system() == 'Darwin' and platform.machine() == 'arm64', 'Require ARM64 macOS for diagnostic compile')
    repo = options.repo.resolve(strict=True)
    packager = load_packager(repo)
    output = options.output.parent.resolve(strict=True) / options.output.name
    require(not output.exists() and not output.is_symlink(), 'Require a fresh diagnostic output directory')
    sdk = options.sdk.resolve(strict=True)
    settings = packager.SOURCE.read_bounded(sdk, 'SDKSettings.json', 64000)
    require(packager.SOURCE.object_from_json(settings).get('CanonicalName') == 'macosx26.5', 'Require macOS SDK 26.5')
    manifest = options.approval_manifest.absolute()
    approval = packager.VERIFIER.read_approval(manifest, options.approval_sha256)
    manifest_bytes = packager.SOURCE.read_bounded(manifest.parent, manifest.name, 64000)
    require(hashlib.sha256(manifest_bytes).hexdigest() == options.approval_sha256, 'Reviewed approval changed before packaging')
    with packager.VERIFIER.verified_inputs(options.derived_inputs.absolute(), approval, inspect_macho=True) as verified:
        output.mkdir(mode=0o700)
        with tempfile.TemporaryDirectory(prefix='.quick-diagnostic-', dir=output) as temporary:
            work = Path(temporary)
            source = work / 'source'
            frozen = packager.freeze_app_source(options.app_source_commit, source)
            entry = stage_fixture(source, work, options.fixture_sha256)
            location = entry.with_name('QuickFixtureLaunchLocation.swift')
            native_guard = entry.parent / 'CaptureRuntime.swift'
            guard_reference = options.app_source_commit + ':diagnostics/sidebar-display-clock/CaptureRuntime.swift'
            native_guard.write_bytes(subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'show', guard_reference],
                cwd=repo, env=GIT_ENV, timeout=20))
            require(digest(native_guard) == options.runtime_guard_sha256, 'Qualified-runner guard differs from its reviewed SHA-256')
            inputs = {path.relative_to(source).as_posix(): digest(path) for path in source.rglob('*') if path.is_file()}
            build = work / 'build'
            build.mkdir()
            modules = packager.stage_modules(verified, source, build)
            publish = work / 'package'
            app = publish / (EXECUTABLE + '.app')
            owner = app / 'Contents/MacOS' / EXECUTABLE
            owner.parent.mkdir(parents=True)
            framework_parent = app / 'Contents/Frameworks'
            framework = framework_parent / packager.PREVIEW.FRAMEWORK
            shutil.copytree(verified.framework, framework, symlinks=True)
            require(packager.PREVIEW.inventory(framework) == verified.inventory, 'Diagnostic framework copy differs')
            linkage = {path.relative_to(app).as_posix(): packager.macos_linkage(path)
                       for path in sorted(packager.VERIFIER.framework_roles(framework))}
            minimum = max(('14.0', *(image['minimumMacOS'] for image in linkage.values())),
                          key=lambda version: tuple(map(int, version.split('.'))))
            commands = packager.swift_commands(source, build, framework_parent, owner, sdk, minimum)
            ordinary = str(source / 'Sources/ChromiumPreview/main.swift')
            require(commands[1].count(ordinary) == 1 and ordinary not in commands[0], 'Unexpected ordinary Swift entry layout')
            index = commands[1].index(ordinary)
            commands[1][index:index + 1] = [str(native_guard), str(location), str(entry)]
            for step, command in enumerate(commands):
                log = output / f'compile-{step}.log'
                with log.open('xb') as stream:
                    completed = subprocess.run(command, cwd=source, stdout=stream, stderr=subprocess.STDOUT, timeout=300)
                require(completed.returncode == 0, 'Diagnostic compile failed. Read ' + str(log))
            compiled = packager.macos_linkage(owner)
            linkage[owner.relative_to(app).as_posix()] = compiled
            owner_linkage = packager.inspect_owner(owner, compiled, verified.exports)
            packager.copy_resources(source, app, verified, approval, manifest_bytes)
            info = packager.package_info(plistlib.loads((source / 'scripts/Info.plist').read_bytes()),
                                        approval['provenance']['derivedCommit'], minimum)
            info.update(CFBundleExecutable=EXECUTABLE, CFBundleIdentifier=BUNDLE_ID,
                        CFBundleName='Alcove Chromium Quick Diagnostic', CFBundleDisplayName='Alcove Chromium Quick Diagnostic')
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info, sort_keys=True))
            roles, images = packager.PREVIEW.signing_inventory(app, verified.policies)
            signature = packager.PREVIEW.inspect(['/usr/bin/codesign', '--verify', '--strict', '--verbose=2', str(app)])
            require(signature['exit'] != 0, 'Diagnostic app unexpectedly sealed')
            require(packager.PREVIEW.inventory(framework) == verified.inventory, 'Diagnostic framework changed during compile')
            require(all(digest(source / name) == sha for name, sha in inputs.items()), 'Diagnostic app sources changed during compile')
            require(all(digest(build / name) == sha for name, sha in modules.items()) and
                    digest(entry) == options.fixture_sha256 and digest(native_guard) == options.runtime_guard_sha256 and
                    digest(location) == LAUNCH_LOCATION_SHA,
                    'Diagnostic module or entry changed during compile')
            receipt = {
                'diagnosticOnly': True, 'ordinaryApp': False, 'engineExecuted': False, 'bundleSealed': False,
                'bundleIdentifier': BUNDLE_ID, 'executable': EXECUTABLE, 'appSourceCommit': options.app_source_commit,
                'approvalSHA256': options.approval_sha256, 'recoveryPatchSHA256': RECOVERY_SHA, 'recoverySourceHashesSHA256': RECOVERY_MAP_SHA,
                'fixtureEntrySHA256': options.fixture_sha256, 'captureRuntimeSHA256': options.runtime_guard_sha256,
                'launchLocationSHA256': LAUNCH_LOCATION_SHA,
                'ordinaryGitInputs': frozen, 'actualSourceInputs': inputs, 'moduleInputs': modules,
                'frameworkSource': verified.report, 'compiledCommands': commands, 'compilerExits': [0, 0],
                'sdkVersion': '26.5', 'sdkSettingsSHA256': hashlib.sha256(settings).hexdigest(),
                'imageSHA256': {name: digest(app / name) for name in images},
                'infoSHA256': digest(app / 'Contents/Info.plist'), 'frameworkInventory': verified.inventory,
                'strictSignatureInspection': signature, 'ownerLinkage': owner_linkage, 'nativeLinkage': linkage, 'roles': roles,
            }
            (publish / 'receipt.json').write_text(json.dumps(receipt, indent=2, sort_keys=True) + '\n')
            publish.rename(output / 'package')
            return output / 'package' / 'receipt.json'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('repo', 'derived-inputs', 'approval-manifest', 'sdk', 'output'):
        parser.add_argument('--' + name, required=True, type=Path)
    for name in ('approval-sha256', 'app-source-commit', 'fixture-sha256', 'runtime-guard-sha256'):
        parser.add_argument('--' + name, required=True)
    try:
        receipt = package(parser.parse_args())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print('Diagnostic compile or packaging refused: ' + str(error), file=sys.stderr)
        return 1
    print(json.dumps({'receipt': str(receipt), 'sha256': digest(receipt), 'runtimeExecuted': False}))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
