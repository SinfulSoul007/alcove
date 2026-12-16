#!/usr/bin/env python3
"""Link a fixed single-process diagnostic app from an approved derived framework."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
from typing import NamedTuple


DIRECTORY = Path(__file__).resolve().parent
REPO = DIRECTORY.parents[1]
EXECUTABLE = 'AlcoveChromiumUBlockDiagnostic'
BUNDLE_ID = 'dev.openbrowser.chromium-derived-ublock-diagnostic'
DIAGNOSTIC = 'diagnostics/original-ublock-native/'
CORE_SMOKE = 'diagnostics/chromium-actual-native/core-smoke/'
SIDEBAR_MOTION = 'diagnostics/chromium-actual-native/sidebar-motion/'
PREPARER = DIAGNOSTIC + 'prepare-ublock-fixture.py'
QA_FILES = {
    DIAGNOSTIC + 'DerivedChromiumUBlockMain.swift': 'main.swift',
    DIAGNOSTIC + 'DerivedChromiumNativeExtensionLane.swift': 'DerivedChromiumNativeExtensionLane.swift',
    DIAGNOSTIC + 'UBlockFixtureLocation.swift': 'UBlockFixtureLocation.swift',
    'diagnostics/sidebar-display-clock/CaptureRuntime.swift': 'CaptureRuntime.swift',
}
SMOKE_FILES = {
    CORE_SMOKE + 'DerivedChromiumCoreSmoke.swift': 'main.swift',
    'diagnostics/sidebar-display-clock/CaptureRuntime.swift': 'CaptureRuntime.swift',
}


class Diagnostic(NamedTuple):
    executable: str
    bundle_id: str
    display_name: str
    qualification: str
    swift: dict[str, str]
    support: tuple[str, ...]
    compiler_options: tuple[str, ...] = ()
    disposable_mac: bool = False


UBLOCK_RECIPE = Diagnostic(EXECUTABLE, BUNDLE_ID, 'Alcove Chromium uBlock Diagnostic',
                           'liveFilteringQualified', QA_FILES, ())
LOCAL_UBLOCK_RECIPE = UBLOCK_RECIPE._replace(support=(
    DIAGNOSTIC + 'run-ublock-fixture.py', DIAGNOSTIC + 'loopback_ublock.py', DIAGNOSTIC + 'official-filter-source.json',
))
SMOKE_RECIPE = Diagnostic('AlcoveChromiumCoreSmoke', 'dev.openbrowser.chromium-derived-core-smoke',
                          'Alcove Chromium Core Smoke', 'coreSmokeQualified', SMOKE_FILES,
                          (CORE_SMOKE + 'loopback_core_smoke.py', CORE_SMOKE + 'check_core_smoke.py',
                           DIAGNOSTIC + 'run-ublock-fixture.py'))


def disposable_recipe(base):
    # The execution boundary is part of the frozen Swift input set and bundle
    # identity. A launch flag cannot turn a hosted binary into a guest owner.
    swift = dict(base.swift)
    del swift['diagnostics/sidebar-display-clock/CaptureRuntime.swift']
    swift[DIAGNOSTIC + 'DisposableMacRuntime.swift'] = 'DisposableMacRuntime.swift'
    return base._replace(executable=base.executable + 'DisposableMac',
                         bundle_id=base.bundle_id + '-disposable-mac',
                         display_name=base.display_name + ' (Disposable Mac)',
                         swift=swift, compiler_options=('-D', 'ALCOVE_DISPOSABLE_MAC'), disposable_mac=True)


DISPOSABLE_UBLOCK_RECIPE = disposable_recipe(LOCAL_UBLOCK_RECIPE)
DISPOSABLE_SMOKE_RECIPE = disposable_recipe(SMOKE_RECIPE)
MOTION_RECIPE = Diagnostic('AlcoveChromiumSidebarMotion', 'dev.openbrowser.chromium-derived-sidebar-motion',
                           'Alcove Chromium Sidebar Motion', 'sidebarMotionQualified', {
                               SIDEBAR_MOTION + 'DerivedChromiumSidebarMotion.swift': 'main.swift',
                               'scripts/SidebarMotionChecks.swift': 'SidebarMotionChecks.swift',
                               'scripts/SidebarRunLoopTelemetry.swift': 'SidebarRunLoopTelemetry.swift',
                               'diagnostics/sidebar-display-clock/CaptureRuntime.swift': 'CaptureRuntime.swift',
                           }, (SIDEBAR_MOTION + 'loopback_sidebar_motion.py',
                               SIDEBAR_MOTION + 'run-sidebar-motion-fixture.py', DIAGNOSTIC + 'run-ublock-fixture.py'),
                           ('-D', 'ALCOVE_DERIVED_SIDEBAR_MOTION'))


def select_recipe(options):
    if getattr(options, 'disposable_mac', False):
        if not options.local_producer or options.sidebar_motion:
            raise ValueError('--disposable-mac requires --local-producer and supports only uBlock or --core-smoke')
        return DISPOSABLE_SMOKE_RECIPE if options.core_smoke else DISPOSABLE_UBLOCK_RECIPE
    if options.sidebar_motion:
        return MOTION_RECIPE
    if options.core_smoke:
        return SMOKE_RECIPE
    return LOCAL_UBLOCK_RECIPE if options.local_producer else UBLOCK_RECIPE


def load_packager():
    spec = importlib.util.spec_from_file_location('alcove_derived_packager', REPO / 'scripts/prepare-derived-chromium-preview.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def frozen_diagnostic(commit, destination, packager, diagnostic):
    environment = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
    environment.update(GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')

    def read(name):
        return subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'show', f'{commit}:{name}'],
                                       cwd=REPO, env=environment, timeout=20)

    recipe = read(PREPARER)
    packager.require(recipe == Path(__file__).read_bytes(), 'Run the diagnostic recipe from the approved app source version')
    destination.mkdir()
    inputs = {PREPARER: hashlib.sha256(recipe).hexdigest()}
    for name, filename in diagnostic.swift.items():
        data = read(name)
        packager.require(0 < len(data) <= 128 * 1024, 'Invalid frozen diagnostic input size: ' + name)
        (destination / filename).write_bytes(data)
        inputs[name] = hashlib.sha256(data).hexdigest()
    for name in diagnostic.support:
        data = read(name)
        packager.require(0 < len(data) <= 128 * 1024 and (REPO / name).read_bytes() == data,
                         'Invalid or changed diagnostic support file: ' + name)
        inputs[name] = hashlib.sha256(data).hexdigest()
    return [str(destination / filename) for filename in diagnostic.swift.values()], inputs


def use_diagnostic_entry(commands, source, diagnostic_paths, require, compiler_options=()):
    ordinary = str(source / 'Sources/ChromiumPreview/main.swift')
    require(commands[1].count(ordinary) == 1 and ordinary not in commands[0], 'Invalid ordinary entry mapping')
    index = commands[1].index(ordinary)
    commands[1][index:index + 1] = diagnostic_paths
    commands[1].extend(compiler_options)


def package(options):
    packager = load_packager()
    require = packager.require
    recipe = select_recipe(options)
    output = options.output.parent.resolve(strict=True) / options.output.name
    require(not output.exists() and not output.is_symlink(), 'Require a fresh diagnostic output directory')
    with packager.verified_build_inputs(options.derived_inputs.absolute(), options.approval_manifest.absolute(),
                                        options.approval_sha256, options.sdk, local_producer=options.local_producer) as checked:
        approval, raw_manifest, verified, sdk, sdk_settings = checked
        output.mkdir(mode=0o700)
        prefix = '.sidebar-motion-' if options.sidebar_motion else '.core-smoke-' if options.core_smoke else '.ublock-diagnostic-'
        with tempfile.TemporaryDirectory(prefix=prefix, dir=output) as storage:
            work = Path(storage)
            source = work / 'source'
            additional_scripts = packager.LOCAL_BUILD_SCRIPTS if options.local_producer else ()
            frozen = packager.freeze_app_source(options.app_source_commit, source, additional_scripts)
            diagnostic = work / 'diagnostic'
            diagnostic_paths, fixture_inputs = frozen_diagnostic(options.app_source_commit, diagnostic, packager, recipe)
            build = work / 'build'
            build.mkdir()
            modules = packager.stage_modules(verified, source, build)
            publish = work / 'package'
            app = publish / (recipe.executable + '.app')
            owner = app / 'Contents/MacOS' / recipe.executable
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
            use_diagnostic_entry(commands, source, diagnostic_paths, require, recipe.compiler_options)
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
            info.update(CFBundleExecutable=recipe.executable, CFBundleIdentifier=recipe.bundle_id,
                        CFBundleName=recipe.display_name, CFBundleDisplayName=recipe.display_name)
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info, sort_keys=True))
            shutil.copyfile(source / 'scripts/Entitlements.plist', publish / 'owner-existing-sandbox.entitlements')
            roles, images = packager.PREVIEW.signing_inventory(app, verified.policies)
            signature = packager.PREVIEW.inspect(['/usr/bin/codesign', '--verify', '--strict', '--verbose=2', str(app)])
            require(signature['exit'] != 0, 'Diagnostic unexpectedly sealed')
            digest = packager.PREVIEW.digest
            require(packager.PREVIEW.inventory(framework) == verified.inventory, 'Diagnostic engine changed during compile')
            require(all(digest(source / name) == sha for name, sha in frozen.items())
                    and all(digest(build / name) == sha for name, sha in modules.items())
                    and all(digest(diagnostic / target) == fixture_inputs[name] for name, target in recipe.swift.items())
                    and all(digest(REPO / name) == fixture_inputs[name] for name in recipe.support),
                    'Diagnostic source or modules changed during compile')
            receipt = {
                'diagnosticOnly': True, 'engineExecuted': False, 'bundleSealed': False, recipe.qualification: False,
                'bundleIdentifier': recipe.bundle_id, 'executable': recipe.executable, 'appSourceCommit': options.app_source_commit,
                'approvalSHA256': options.approval_sha256, 'frameworkSource': verified.report, 'frameworkInventory': verified.inventory,
                'appSourceSHA256': frozen, 'fixtureSHA256': fixture_inputs, 'moduleSHA256': modules,
                'commands': commands, 'compilerExits': [0, 0], 'sdkSettingsSHA256': hashlib.sha256(sdk_settings).hexdigest(),
                'imagesSHA256': {name: digest(app / name) for name in images}, 'infoSHA256': digest(app / 'Contents/Info.plist'),
                'ownerLinkage': owner_report, 'roles': roles, 'nativeLinkage': linkage, 'strictSignatureInspection': signature,
            }
            if recipe.disposable_mac:
                receipt.update(executionTarget='disposable-mac', productQualified=False)
            (publish / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
            publish.rename(output / 'package')
            return output / 'package' / 'receipt.json'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('derived-inputs', 'approval-manifest', 'output', 'sdk'):
        parser.add_argument('--' + name, required=True, type=Path)
    for name in ('approval-sha256', 'app-source-commit'):
        parser.add_argument('--' + name, required=True)
    parser.add_argument('--local-producer', action='store_true',
                        help='Use the approved local framework and its matching Xcode and SDK')
    parser.add_argument('--disposable-mac', action='store_true',
                        help='Build a separate local-producer diagnostic for an opted-in disposable Mac')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--core-smoke', action='store_true')
    mode.add_argument('--sidebar-motion', action='store_true')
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
