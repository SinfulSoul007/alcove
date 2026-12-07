#!/usr/bin/env python3
"""Link a separate uBlock diagnostic app from an approved derived framework."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile


DIRECTORY = Path(__file__).resolve().parent
REPO = DIRECTORY.parents[1]
EXECUTABLE = 'AlcoveChromiumUBlockDiagnostic'
BUNDLE_ID = 'dev.openbrowser.chromium-derived-ublock-diagnostic'
DIAGNOSTIC = 'diagnostics/original-ublock-native/'
QA_FILES = {
    DIAGNOSTIC + 'DerivedChromiumUBlockMain.swift': 'main.swift',
    DIAGNOSTIC + 'DerivedChromiumNativeExtensionLane.swift': 'DerivedChromiumNativeExtensionLane.swift',
    DIAGNOSTIC + 'UBlockFixtureLocation.swift': 'UBlockFixtureLocation.swift',
    'diagnostics/sidebar-display-clock/CaptureRuntime.swift': 'CaptureRuntime.swift',
}


def load_packager():
    spec = importlib.util.spec_from_file_location('alcove_derived_packager', REPO / 'scripts/prepare-derived-chromium-preview.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def frozen_diagnostic(commit, destination, packager):
    environment = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
    environment.update(GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')

    def read(name):
        return subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'show', f'{commit}:{name}'],
                                       cwd=REPO, env=environment, timeout=20)

    script = DIAGNOSTIC + Path(__file__).name
    recipe = read(script)
    packager.require(recipe == Path(__file__).read_bytes(), 'Run the diagnostic recipe from the approved app source version')
    destination.mkdir()
    inputs = {script: hashlib.sha256(recipe).hexdigest()}
    for name, filename in QA_FILES.items():
        data = read(name)
        packager.require(0 < len(data) <= 128 * 1024, 'Invalid frozen diagnostic input size: ' + name)
        (destination / filename).write_bytes(data)
        inputs[name] = hashlib.sha256(data).hexdigest()
    return [str(destination / filename) for filename in QA_FILES.values()], inputs


def package(options):
    packager = load_packager()
    require = packager.require
    output = options.output.parent.resolve(strict=True) / options.output.name
    require(not output.exists() and not output.is_symlink(), 'Require a fresh diagnostic output directory')
    approval_path = options.approval_manifest.absolute()
    approval = packager.VERIFIER.read_approval(approval_path, options.approval_sha256)
    raw_manifest = packager.SOURCE.read_bounded(approval_path.parent, approval_path.name, 64_000)
    require(hashlib.sha256(raw_manifest).hexdigest() == options.approval_sha256, 'Approval changed before link')
    with packager.VERIFIER.verified_inputs(options.derived_inputs.absolute(), approval, inspect_macho=True) as verified:
        require(platform.system() == 'Darwin' and platform.machine() == 'arm64', 'Require ARM64 macOS')
        sdk = options.sdk.resolve(strict=True)
        sdk_settings = packager.SOURCE.read_bounded(sdk, 'SDKSettings.json', 64_000)
        require(packager.SOURCE.object_from_json(sdk_settings).get('CanonicalName') == 'macosx26.5', 'Require macOS SDK 26.5')
        output.mkdir(mode=0o700)
        with tempfile.TemporaryDirectory(prefix='.ublock-diagnostic-', dir=output) as storage:
            work = Path(storage)
            source = work / 'source'
            frozen = packager.freeze_app_source(options.app_source_commit, source)
            diagnostic = work / 'diagnostic'
            diagnostic_paths, fixture_inputs = frozen_diagnostic(options.app_source_commit, diagnostic, packager)
            build = work / 'build'
            build.mkdir()
            modules = packager.stage_modules(verified, source, build)
            publish = work / 'package'
            app = publish / (EXECUTABLE + '.app')
            owner = app / 'Contents/MacOS' / EXECUTABLE
            owner.parent.mkdir(parents=True)
            parent = app / 'Contents/Frameworks'
            framework = parent / packager.PREVIEW.FRAMEWORK
            shutil.copytree(verified.framework, framework, symlinks=True)
            require(packager.PREVIEW.inventory(framework) == verified.inventory, 'Copied engine differs from approval')
            linkage = {path.relative_to(app).as_posix(): packager.macos_linkage(path)
                       for path in sorted(packager.VERIFIER.framework_roles(framework))}
            minimum = max(('14.0', *(entry['minimumMacOS'] for entry in linkage.values())),
                          key=lambda value: tuple(map(int, value.split('.'))))
            commands = packager.swift_commands(source, build, parent, owner, sdk, minimum)
            ordinary = str(source / 'Sources/ChromiumPreview/main.swift')
            require(commands[1].count(ordinary) == 1 and ordinary not in commands[0], 'Invalid ordinary entry mapping')
            index = commands[1].index(ordinary)
            commands[1][index:index + 1] = diagnostic_paths
            for index, command in enumerate(commands):
                log = output / f'compile-{index}.log'
                with log.open('xb') as stream:
                    result = subprocess.run(command, cwd=source, stdout=stream, stderr=subprocess.STDOUT, timeout=300)
                require(result.returncode == 0, 'Diagnostic compile failed. Read ' + str(log))
            compiled = packager.macos_linkage(owner)
            linkage[owner.relative_to(app).as_posix()] = compiled
            owner_report = packager.inspect_owner(owner, compiled, verified.exports)
            packager.copy_resources(source, app, verified, approval, raw_manifest)
            info = packager.package_info(plistlib.loads((source / 'scripts/Info.plist').read_bytes()),
                                        approval['provenance']['derivedCommit'], minimum)
            info.update(CFBundleExecutable=EXECUTABLE, CFBundleIdentifier=BUNDLE_ID,
                        CFBundleName='Alcove Chromium uBlock Diagnostic', CFBundleDisplayName='Alcove Chromium uBlock Diagnostic')
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info, sort_keys=True))
            shutil.copyfile(source / 'scripts/Entitlements.plist', publish / 'owner-existing-sandbox.entitlements')
            roles, images = packager.PREVIEW.signing_inventory(app, verified.policies)
            signature = packager.PREVIEW.inspect(['/usr/bin/codesign', '--verify', '--strict', '--verbose=2', str(app)])
            require(signature['exit'] != 0, 'Diagnostic unexpectedly sealed')
            digest = packager.PREVIEW.digest
            require(packager.PREVIEW.inventory(framework) == verified.inventory, 'Diagnostic engine changed during compile')
            require(all(digest(source / name) == sha for name, sha in frozen.items())
                    and all(digest(build / name) == sha for name, sha in modules.items())
                    and all(digest(diagnostic / target) == fixture_inputs[name] for name, target in QA_FILES.items()),
                    'Diagnostic source or modules changed during compile')
            receipt = {
                'diagnosticOnly': True, 'engineExecuted': False, 'bundleSealed': False, 'liveFilteringQualified': False,
                'bundleIdentifier': BUNDLE_ID, 'executable': EXECUTABLE, 'appSourceCommit': options.app_source_commit,
                'approvalSHA256': options.approval_sha256, 'frameworkSource': verified.report, 'frameworkInventory': verified.inventory,
                'appSourceSHA256': frozen, 'fixtureSHA256': fixture_inputs, 'moduleSHA256': modules,
                'commands': commands, 'compilerExits': [0, 0], 'sdkSettingsSHA256': hashlib.sha256(sdk_settings).hexdigest(),
                'imagesSHA256': {name: digest(app / name) for name in images}, 'infoSHA256': digest(app / 'Contents/Info.plist'),
                'ownerLinkage': owner_report, 'roles': roles, 'nativeLinkage': linkage, 'strictSignatureInspection': signature,
            }
            (publish / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
            publish.rename(output / 'package')
            return output / 'package' / 'receipt.json'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('derived-inputs', 'approval-manifest', 'output', 'sdk'):
        parser.add_argument('--' + name, required=True, type=Path)
    for name in ('approval-sha256', 'app-source-commit'):
        parser.add_argument('--' + name, required=True)
    try:
        receipt = package(parser.parse_args())
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError,
            plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print('Diagnostic compile or packaging refused: ' + str(error), file=sys.stderr)
        return 1
    print(json.dumps({'receipt': str(receipt), 'runtimeExecuted': False}))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
