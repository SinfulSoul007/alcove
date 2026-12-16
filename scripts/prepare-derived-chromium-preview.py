#!/usr/bin/env python3
"""Build an unsealed derived Chromium preview from separately approved inputs."""
import argparse
import base64
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

from importlib.util import module_from_spec, spec_from_file_location


REPO = Path(__file__).resolve().parents[1]
SPEC = spec_from_file_location('alcove_derived_verifier', REPO / 'scripts/verify-derived-chromium-inputs.py')
VERIFIER = module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFIER)
PREVIEW = VERIFIER.PREVIEW
SOURCE = VERIFIER.SOURCE
require = SOURCE.require
PRODUCT = 'Alcove Chromium Derived'
EXECUTABLE = 'AlcoveChromiumDerived'
BUNDLE_ID = 'dev.openbrowser.chromium-derived-preview'
BUILD_SCRIPTS = (
    'scripts/prepare-derived-chromium-preview.py', 'scripts/verify-derived-chromium-inputs.py',
    'scripts/prepare-chromium-preview.py', 'scripts/build-hosted-derived-engine.py', 'scripts/check-engine-source.py',
)
LOCAL_BUILD_SCRIPTS = (
    'scripts/verify-local-derived-chromium-inputs.py', 'scripts/build-local-derived-engine.py',
    'scripts/local-engine-compiler-readiness.py',
)
SOURCE_PATHS = (
    'Sources/Browser', 'Sources/BrowserCore', 'Sources/ChromiumPreview/main.swift',
    'Resources/WebsiteProtection', 'vendor/ardia-engine-services',
    'LICENSE', 'scripts/Info.plist', 'scripts/Entitlements.plist', 'engine/alcove/source-lock.json',
    *BUILD_SCRIPTS,
)
SERVICES = ('extension_catalog.h', 'downloads.h', 'module.modulemap')
APP_ENGINE_RESOURCES = {
    'Ardia-LICENSE.txt', 'Ardia-NOTICE.txt', 'Chromium-LICENSE.txt',
    VERIFIER.C_HEADER, VERIFIER.OBJC_HEADER, VERIFIER.SOURCE_LOCK,
    'source/' + VERIFIER.HOSTED.SOURCE_ARCHIVE, 'source/derived-ardia-source.tar.gz',
    *('source/' + name for name in VERIFIER.HOSTED.PATCHES),
    'gclient-config.txt', 'dependency-revisions.json', 'args.gn',
}


def freeze_app_source(commit, destination, additional_scripts=()):
    require(SOURCE.hex_digest(commit, 40), 'Supply the exact Alcove app source commit')
    git = ['/usr/bin/git', '--no-replace-objects']
    # A partial checkout may otherwise fetch missing compiler inputs on read.
    environment = dict(os.environ, GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')
    actual = subprocess.check_output([*git, 'rev-parse', '--verify', commit + '^{commit}'],
                                     cwd=REPO, env=environment, text=True, timeout=15).strip()
    require(actual == commit, 'App source must identify a Git commit')
    listing = subprocess.check_output([*git, 'ls-tree', '-rz', '--full-tree', commit, '--', *SOURCE_PATHS, *additional_scripts],
                                      cwd=REPO, env=environment, timeout=15)
    entries = []
    for record in listing.split(b'\0')[:-1]:
        identity, raw_name = record.split(b'\t', 1)
        mode, kind, blob = identity.decode('ascii').split()
        name = raw_name.decode('utf-8')
        SOURCE.path_parts(name)
        require(mode in ('100644', '100755') and kind == 'blob' and SOURCE.hex_digest(blob, 40),
                'App input must be a regular Git blob: ' + name)
        entries.append((name, blob))
    require(len(entries) > 0 and len({name for name, _ in entries}) == len(entries),
            'App source contains missing or duplicate inputs')
    hashes = {}
    # Ask Git for exact object bytes, without a checkout or archive filters.
    with tempfile.TemporaryFile() as content:
        subprocess.run([*git, 'cat-file', '--batch'],
                       input=b''.join(blob.encode('ascii') + b'\n' for _, blob in entries),
                       stdout=content, cwd=REPO, env=environment, timeout=60, check=True)
        content.seek(0)
        for name, blob in entries:
            actual, kind, raw_size = content.readline(256).split()
            size = int(raw_size)
            require(actual.decode('ascii') == blob and kind == b'blob' and 0 <= size <= 64 * 1024 * 1024,
                    'Git input does not match its listed blob: ' + name)
            data = content.read(size)
            prefix = f'blob {size}\0'.encode('ascii')
            require(len(data) == size and content.read(1) == b'\n'
                    and hashlib.sha1(prefix + data).hexdigest() == blob, 'Git blob bytes differ: ' + name)
            path = destination / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            hashes[name] = hashlib.sha256(data).hexdigest()
    for name in (*BUILD_SCRIPTS, *additional_scripts, 'engine/alcove/source-lock.json'):
        require(hashes.get(name) == PREVIEW.digest(REPO / name),
                'Run the packager from the selected source version: ' + name)
    return hashes


def package_info(base, derived_commit, minimum, *, include_release_identity=False):
    info = dict(base, CFBundleExecutable=EXECUTABLE, CFBundleIdentifier=BUNDLE_ID,
                CFBundleName=PRODUCT, CFBundleDisplayName=PRODUCT, NSPrincipalClass='BrowserCrApplication',
                AlcoveChromiumEngineSource=derived_commit, AlcovePreviewRuntimeQualified=False,
                LSMinimumSystemVersion=minimum,
                NSBluetoothAlwaysUsageDescription='Websites can request a Bluetooth device. Alcove lets you choose the device before connecting.',
                NSLocalNetworkUsageDescription='Alcove uses the local network to find casting devices and connect websites to devices you choose.',
                NSBonjourServices=['_googlecast._tcp'],
                NSLocationUsageDescription='Websites can request your location. Alcove asks before sharing it.',
                NSLocationWhenInUseUsageDescription='Websites can request your location. Alcove asks before sharing it.',
                NSAudioCaptureUsageDescription='Websites you share a tab, window or screen with may request its audio.')
    for key in ('AlcoveUpdateProduct', 'AlcoveUpdateSigningPublicKey', 'CFBundleIconFile'):
        info.pop(key, None)
    if include_release_identity:
        tag = base.get('AlcoveReleaseTag')
        number = r'(?:0|[1-9][0-9]*)'
        canonical = rf'v({number}\.{number}\.{number})-preview\.({number})'
        match = re.fullmatch(canonical, tag) if isinstance(tag, str) else None
        require(base.get('CFBundleIdentifier') == 'dev.openbrowser.mac' and match is not None
                and match[1] == base.get('CFBundleShortVersionString'), 'Invalid source preview version or tag')
        info.update(AlcoveReleaseTag=f'v{match[1]}-chromium-derived-preview.{match[2]}',
                    AlcoveUpdateProduct=BUNDLE_ID)
        if 'AlcoveUpdateSigningPublicKey' in base:
            key = base['AlcoveUpdateSigningPublicKey']
            try:
                decoded = base64.b64decode(key, validate=True)
            except (TypeError, ValueError):
                decoded = b''
            require(len(decoded) == 32 and base64.b64encode(decoded).decode('ascii') == key,
                    'Invalid source publisher public key')
            info['AlcoveUpdateSigningPublicKey'] = key
    return info


def stage_modules(verified, source, build):
    ardiacore = build / 'ArdiaCore'
    ardiacore.mkdir()
    shutil.copyfile(verified.snapshot / VERIFIER.OBJC_HEADER, ardiacore / 'ArdiaCore.h')
    (ardiacore / 'module.modulemap').write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    services = build / 'ArdiaEngineServices'
    services.mkdir()
    adapters = source / 'vendor/ardia-engine-services'
    require(PREVIEW.digest(adapters / 'ac_engine.h') == PREVIEW.SERVICE_HEADER_SHA256,
            'Frozen app service adapters must match the reviewed base C ABI')
    for name in SERVICES:
        shutil.copyfile(adapters / name, services / name)
    shutil.copyfile(verified.snapshot / VERIFIER.C_HEADER, services / 'ac_engine.h')
    return {path.relative_to(build).as_posix(): PREVIEW.digest(path)
            for directory in (ardiacore, services) for path in directory.iterdir()}


def swift_commands(source, build, framework_parent, owner, sdk, minimum):
    core = sorted((source / 'Sources/BrowserCore').glob('*.swift'))
    browser = sorted(path for path in (source / 'Sources/Browser').glob('*.swift') if path.name != 'main.swift')
    entry = source / 'Sources/ChromiumPreview/main.swift'
    require(core and browser and entry.is_file(), 'Missing dedicated Chromium app compiler inputs')
    command = ['/usr/bin/xcrun', 'swiftc', '-sdk', str(sdk), '-target', f'arm64-apple-macosx{minimum}',
               '-module-cache-path', str(build / 'cache'), '-O', '-whole-module-optimization']
    return [
        [*command, '-parse-as-library', '-emit-object', '-emit-module', '-module-name', 'BrowserCore',
         *map(str, core), '-o', str(build / 'BrowserCore.o'), '-emit-module-path', str(build / 'BrowserCore.swiftmodule')],
        [*command, '-D', 'ALCOVE_DERIVED_ENGINE_IDENTITY', '-I', str(build), '-I', str(build / 'ArdiaCore'),
         '-I', str(build / 'ArdiaEngineServices'), '-F', str(framework_parent), '-framework', 'Chromium Framework',
         '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks', *map(str, browser), str(entry),
         str(build / 'BrowserCore.o'), '-o', str(owner)],
    ]


def macos_linkage(path):
    version = PREVIEW.inspect(['/usr/bin/xcrun', 'vtool', '-show-build', str(path)])
    # Apple's classic otool reads a final parenthesis as an archive member,
    # which misidentifies real Chromium Helper (Alerts) executable paths.
    dependencies = PREVIEW.inspect(['/usr/bin/xcrun', 'llvm-objdump', '--macho', '--dylibs-used', str(path)])
    require(version['exit'] == 0 and dependencies['exit'] == 0, 'Could not inspect macOS image: ' + path.name)
    minimum = re.findall(r'^\s*minos\s+(\d+\.\d+(?:\.\d+)?)\s*$', version['output'], re.M)
    if not minimum and 'LC_VERSION_MIN_MACOSX' in version['output']:
        minimum = re.findall(r'^\s*version\s+(\d+\.\d+(?:\.\d+)?)\s*$', version['output'], re.M)
    else:
        require(re.search(r'^\s*platform\s+MACOS\s*$', version['output'], re.M),
                'Derived image is not a macOS binary: ' + path.name)
    require(len(minimum) == 1, 'Could not determine macOS deployment floor: ' + path.name)
    return {'minimumMacOS': minimum[0], 'buildVersion': version, 'dependencies': dependencies}


def inspect_owner(owner, linkage, framework_exports):
    expected_framework = f'@executable_path/../Frameworks/{PREVIEW.FRAMEWORK}/Versions/{PREVIEW.VERSION}/Chromium Framework'
    dependencies = linkage['dependencies']['output']
    require(expected_framework in dependencies and 'libBrowserCore.dylib' not in dependencies,
            'Derived owner must link the packaged Chromium framework and static BrowserCore')
    archs = PREVIEW.inspect(['/usr/bin/xcrun', 'lipo', '-archs', str(owner)])
    loads = PREVIEW.inspect(['/usr/bin/otool', '-l', str(owner)])
    imports = PREVIEW.inspect(['/usr/bin/xcrun', 'dyld_info', '-imports', str(owner)])
    require(archs['exit'] == 0 and archs['output'].split() == ['arm64']
            and loads['exit'] == 0 and 'path @executable_path/../Frameworks ' in loads['output']
            and imports['exit'] == 0, 'Could not verify derived owner architecture, rpath or imports')
    symbols = set(re.findall(r'^\s*0x[0-9a-fA-F]+\s+(\S+)\s+\(from Chromium Framework\)\s*$',
                             imports['output'], re.M))
    require('_OBJC_CLASS_$_ArdiaCoreEngine' in symbols and symbols <= framework_exports,
            'Linked derived owner imports are not covered by the actual framework exports')
    return {'archs': archs, 'loads': loads, 'chromiumImports': sorted(symbols)}


def copy_resources(source, app, verified, approval, manifest, *, for_browser=False):
    resources = app / 'Contents/Resources'
    resources.mkdir()
    shutil.copyfile(source / 'LICENSE', resources / 'Alcove-LICENSE.txt')
    shutil.copytree(source / 'Sources/Browser/ReaderAssets', resources / 'ReaderAssets')
    shutil.copytree(source / 'Resources/WebsiteProtection', resources / 'WebsiteProtection')
    engine = resources / 'DerivedEngineSource'
    # The diagnostic runner needs complete compiler receipts for replay. They
    # contain local machine paths. Ship only source, notices and build inputs
    # with the browser and keep its full evidence outside the .app.
    names = APP_ENGINE_RESOURCES if for_browser else set(approval['files']) - {VERIFIER.FRAMEWORK_ARCHIVE}
    require(names <= approval['files'].keys(), 'Missing corresponding source or notices')
    for name in sorted(names):
        pin = approval['files'][name]
        target = engine / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(verified.snapshot / name, target)
        PREVIEW.authenticate(target, pin['bytes'], pin['sha256'])
    if for_browser:
        portable = {
            'engineCommit': approval['provenance']['derivedCommit'],
            'engineKey': approval['provenance']['engineKey'],
            'files': {name: approval['files'][name] for name in sorted(names)},
        }
        (engine / 'sources.json').write_text(json.dumps(portable, indent=2, sort_keys=True) + '\n')
    else:
        (engine / 'approved-inputs.json').write_bytes(manifest)


def build_app_icon(source, build, resources, sdk):
    # Use the same art and AppKit decoder check as the WebKit app.
    generator = build / 'make-icon'
    subprocess.run(['/usr/bin/xcrun', 'swiftc', '-sdk', str(sdk), '-module-cache-path', str(build / 'cache'),
                    '-target', 'arm64-apple-macosx14.0', str(source / 'scripts/Icon.swift'), '-o', str(generator)],
                   cwd=source, check=True, timeout=180)
    subprocess.run([str(generator), str(build / 'Alcove.iconset')], cwd=build, check=True, timeout=60)
    icon = SOURCE.read_bounded(build, 'Alcove.icns', 4 * 1024 * 1024)
    require(len(icon) > 8 and icon[:4] == b'icns' and int.from_bytes(icon[4:8], 'big') == len(icon),
            'Invalid generated Alcove app icon')
    target = resources / 'Alcove.icns'
    target.write_bytes(icon)
    return SOURCE.digest(icon)


def producer_verifier(local_producer):
    return VERIFIER.load_repo_script('verify-local-derived-chromium-inputs.py') if local_producer else VERIFIER


@contextmanager
def verified_build_inputs(bundle, manifest_path, manifest_hash, sdk, *, local_producer):
    """Keep the verified framework snapshot alive throughout either app or diagnostic compilation."""
    verifier = producer_verifier(local_producer)
    approval = verifier.read_approval(manifest_path, manifest_hash)
    manifest = SOURCE.read_bounded(manifest_path.parent, manifest_path.name, 64_000)
    require(SOURCE.digest(manifest) == manifest_hash, 'Approval file changed before packaging')
    with verifier.verified_inputs(bundle, approval, inspect_macho=True) as verified:
        require(platform.system() == 'Darwin' and platform.machine() == 'arm64',
                'Derived app packaging requires an ARM64 macOS build environment')
        sdk = sdk.resolve(strict=True)
        settings = SOURCE.read_bounded(sdk, 'SDKSettings.json', 64_000)
        local = verified.report['localCompiler'] if local_producer else None
        sdk_version = local['sdkVersion'] if local is not None else '26.5'
        require(SOURCE.object_from_json(settings).get('CanonicalName') == 'macosx' + sdk_version,
                f'Require the macOS {sdk_version} SDK')
        if local is not None:
            require(SOURCE.digest(settings) == local['sdkSettingsSHA256'],
                    'App SDK settings differ from the approved local compiler receipt')
            xcode = PREVIEW.inspect(['/usr/bin/xcodebuild', '-version'])
            selected = PREVIEW.inspect(['/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path'])
            version = PREVIEW.inspect(['/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-version'])
            require(xcode['exit'] == selected['exit'] == version['exit'] == 0 and xcode['output'].strip() == local['xcode']
                    and version['output'].strip() == sdk_version
                    and Path(selected['output'].strip()).resolve(strict=True) == sdk,
                    'Select the matching full Xcode and SDK for local app packaging')
        yield approval, manifest, verified, sdk, settings


def package(bundle, manifest_path, manifest_hash, output, sdk, source_commit, *, local_producer=False):
    output = output.parent.resolve(strict=True) / output.name
    require(not output.exists() and not output.is_symlink(), 'Require a fresh derived output directory')
    with verified_build_inputs(bundle, manifest_path, manifest_hash, sdk, local_producer=local_producer) as checked:
        approval, manifest, verified, sdk, settings = checked
        output.mkdir(mode=0o700)
        with tempfile.TemporaryDirectory(prefix='.derived-app-', dir=output) as temporary:
            work = Path(temporary)
            source = work / 'source'
            extra = LOCAL_BUILD_SCRIPTS if local_producer else ()
            inputs = freeze_app_source(source_commit, source, (*extra, 'scripts/Icon.swift'))
            build = work / 'compile'
            build.mkdir()
            module_hashes = stage_modules(verified, source, build)
            publish = work / 'package'
            app = publish / (EXECUTABLE + '.app')
            owner = app / 'Contents/MacOS' / EXECUTABLE
            owner.parent.mkdir(parents=True)
            framework_parent = app / 'Contents/Frameworks'
            framework = framework_parent / PREVIEW.FRAMEWORK
            shutil.copytree(verified.framework, framework, symlinks=True)
            require(PREVIEW.inventory(framework) == verified.inventory, 'Copied derived framework differs from verification')
            linkage = {path.relative_to(app).as_posix(): macos_linkage(path)
                       for path in sorted(VERIFIER.framework_roles(framework))}
            minimum = max(('14.0', *(report['minimumMacOS'] for report in linkage.values())),
                          key=lambda text: tuple(map(int, text.split('.'))))
            commands = swift_commands(source, build, framework_parent, owner, sdk, minimum)
            for index, command in enumerate(commands):
                log = output / f'compile-{index}.log'
                with log.open('x') as stream:
                    result = subprocess.run(command, cwd=source, stdout=stream, stderr=subprocess.STDOUT)
                require(result.returncode == 0, f'Compile failed. See {log}')
            compiled = macos_linkage(owner)
            owner_report = inspect_owner(owner, compiled, verified.exports)
            linkage[owner.relative_to(app).as_posix()] = compiled
            copy_resources(source, app, verified, approval, manifest, for_browser=True)
            icon_hash = build_app_icon(source, build, app / 'Contents/Resources', sdk)
            info = package_info(plistlib.loads((source / 'scripts/Info.plist').read_bytes()),
                                approval['provenance']['derivedCommit'], minimum, include_release_identity=True)
            info['CFBundleIconFile'] = 'Alcove'
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info, sort_keys=True))
            shutil.copyfile(source / 'scripts/Entitlements.plist', publish / 'owner-existing-sandbox.entitlements')
            role_plan, images = PREVIEW.signing_inventory(app, verified.policies)
            signature = PREVIEW.inspect(['/usr/bin/codesign', '--verify', '--strict', '--verbose=2', str(app)])
            require(signature['exit'] != 0, 'Unexpected sealed derived bundle')
            require(PREVIEW.inventory(framework) == verified.inventory, 'Derived framework changed during app build')
            require(all(PREVIEW.digest(source / name) == digest for name, digest in inputs.items())
                    and all(PREVIEW.digest(build / name) == digest for name, digest in module_hashes.items()),
                    'Frozen app compiler inputs changed during build')
            app_report = {
                'app': str(output / 'package' / app.name), 'appSourceCommit': source_commit,
                'appSourceSHA256': inputs, 'approvalSHA256': manifest_hash, **verified.report,
                'sdk': str(sdk), 'sdkSettingsSHA256': SOURCE.digest(settings), 'minimumMacOS': minimum,
                'compilerExits': [0, 0], 'compilerCommands': commands, 'compilerModuleSHA256': module_hashes,
                'bundleIdentifier': BUNDLE_ID, 'derivedIdentityGate': True, 'updatesEnabled': False,
                'updateProduct': info['AlcoveUpdateProduct'], 'updateReleaseTag': info['AlcoveReleaseTag'],
                'ownerSHA256': PREVIEW.digest(owner), 'infoSHA256': PREVIEW.digest(app / 'Contents/Info.plist'),
                'iconSHA256': icon_hash,
                'nativeImages': images, 'nativeImageLinkage': linkage, 'ownerLinkage': owner_report,
                'frameworkInventory': verified.inventory, 'frameworkExports': sorted(verified.exports),
                'signingOrderInventory': role_plan,
                'bundleSealed': False, 'strictBundleSignature': signature,
                'engineExecuted': False, 'browserExecuted': False, 'distributionQualified': False,
            }
            (publish / 'receipt.json').write_text(json.dumps(app_report, indent=2) + '\n')
            publish.rename(output / 'package')
            return app_report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--derived-inputs', required=True, type=Path)
    parser.add_argument('--approval-manifest', required=True, type=Path)
    parser.add_argument('--approval-sha256', required=True)
    parser.add_argument('--app-source-commit', required=True)
    parser.add_argument('--sdk', required=True, type=Path)
    parser.add_argument('--local-producer', action='store_true', help='Require separately approved local compiler inputs')
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    try:
        result = package(args.derived_inputs.absolute(), args.approval_manifest.absolute(), args.approval_sha256,
                         args.output.absolute(), args.sdk, args.app_source_commit, local_producer=args.local_producer)
    except (OSError, ValueError, TypeError, KeyError, IndexError, tarfile.TarError,
            plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f'Derived Chromium app packaging failed: {error}', file=sys.stderr)
        return 1
    print(json.dumps({key: result[key] for key in ('app', 'appSourceCommit', 'approvedArtifact', 'bundleIdentifier',
                                                  'ownerSHA256', 'machoInspection', 'bundleSealed', 'runtimeQualified')},
                     indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
