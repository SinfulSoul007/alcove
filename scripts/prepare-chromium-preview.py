#!/usr/bin/env python3
"""Build and stage Alcove's Chromium preview offline; never sign or launch it.

--engine-inputs uses the retained work/chromium-engine-spike input layout. Every
vendor input used here has a fixed digest; no retained script is imported/run.
The output is intentionally unsealed and must not be distributed as a release.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import posixpath
import shutil
import stat
import subprocess
import tarfile
import tempfile


FRAMEWORK = 'Chromium Framework.framework'
VERSION = '158.0.8127.88'
SOURCE = '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
IMAGE_SHA256 = '654c69079880c5352f802fb1f854f679eaccf4a027d39366dd8bb730e5d3e4fb'
SERVICE_HEADER_SHA256 = 'ffd195dce6886f629005ad4c5e23019581b861396de11023e0d2a075d0989b4c'
HEADER_INPUT = 'references/ArdiaCore.h'
POLICY_INPUTS = ('gpu.entitlements', 'renderer.entitlements')
INPUTS = {
    'ArdiaCore-659b17962c65.tar.xz': (104312916, '4cfd922bd97d6857e1ff5ba0c081c4fd6d601c3c55fe9d9d744980bf094ede04'),
    'ArdiaCore-659b17962c65-source.tar.xz': (6787708, 'ee86fbeae4675d8399547df895b152e4e4d90bb755b9d06b256a77b5bc49be45'),
    HEADER_INPUT: (18868, '230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d'),
    'references/NOTICE': (4021, '8d4d8a52fb6f278ed8e84e1b2062f368b91a2a777a498b31d1ac54137e869e5d'),
    'references/launch-policy/embed.sh': (3127, 'f933579ce2e669e8cd710354bc0d908de8ab8417cb8fb7f8cd672178afa634c1'),
    'references/launch-policy/Info.plist': (5669, '333c199942935f53fc3fcb70a7dfda02ea0e9d7c11f0818a771bff9ee46760c6'),
    'references/launch-policy/gpu.entitlements': (241, '958648f799e436860b51eaf55ec8f92d2c62da17001e23d96bc05ffc748f2a2a'),
    'references/launch-policy/renderer.entitlements': (241, '958648f799e436860b51eaf55ec8f92d2c62da17001e23d96bc05ffc748f2a2a'),
}
HELPERS = {
    'Chromium Helper.app': None,
    'Chromium Helper (Alerts).app': None,
    'Chromium Helper (GPU).app': 'gpu.entitlements',
    'Chromium Helper (Renderer).app': 'renderer.entitlements',
    'Chromium Helper (Aperitif).app': None,
    'Chromium Helper (Aperitif Alerts).app': None,
    'Chromium Helper (Aperitif GPU).app': 'gpu.entitlements',
    'Chromium Helper (Aperitif Renderer).app': 'renderer.entitlements',
}
TOOLS = {'chrome_crashpad_handler', 'app_mode_loader', 'web_app_shortcut_copier'}
MACH_MAGICS = {bytes.fromhex(value) for value in ['cffaedfe', 'feedfacf', 'cafebabe', 'bebafeca', 'cefaedfe', 'feedface', 'cafebabf', 'bfbafeca']}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as source:
        for block in iter(lambda: source.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def authenticate(path, size, expected):
    require(path.is_file() and path.stat().st_size == size and digest(path) == expected,
            'Input differs from authenticated pin: ' + str(path))


def pinned_bytes(engine_inputs, name):
    path = engine_inputs / name
    size, expected = INPUTS[name]
    with path.open('rb') as stream:
        payload = stream.read(size + 1)
    require(len(payload) == size and hashlib.sha256(payload).hexdigest() == expected,
            'Input snapshot differs from authenticated pin: ' + str(path))
    return payload


def archive_inventory(path):
    result = {}
    if hasattr(path, 'read'):
        path.seek(0)
        source = tarfile.open(fileobj=path, mode='r:xz')
    else:
        source = tarfile.open(path, 'r:xz')
    with source as archive:
        for member in archive:
            name = PurePosixPath(member.name)
            require(name.parts and name.parts[0] == FRAMEWORK and not name.is_absolute()
                    and '..' not in name.parts and name.as_posix() == member.name
                    and member.name not in result and not member.mode & 0o7000,
                    'Unsafe/duplicate archive member: ' + member.name)
            entry = {'mode': member.mode & 0o777}
            if member.isfile():
                require(member.size <= 400 * 1024 * 1024, 'Archive member exceeds engine bound')
                with archive.extractfile(member) as source:
                    value = hashlib.sha256()
                    for block in iter(lambda: source.read(1024 * 1024), b''):
                        value.update(block)
                entry.update(type='file', bytes=member.size, sha256=value.hexdigest())
            elif member.isdir():
                entry.update(type='directory')
            elif member.issym():
                target = PurePosixPath(member.linkname)
                resolved = PurePosixPath(posixpath.normpath(str(name.parent / target)))
                require(not target.is_absolute() and resolved.parts and resolved.parts[0] == FRAMEWORK
                        and '..' not in resolved.parts, 'Framework link escapes its bundle: ' + member.name)
                entry.update(type='link', target=member.linkname)
            else:
                raise ValueError('Unsupported archive member: ' + member.name)
            result[member.name] = entry
    # No archive entry may write through another entry's symlink or regular file.
    for name in result:
        for parent in PurePosixPath(name).parents:
            require(str(parent) not in result or result[str(parent)]['type'] == 'directory',
                    'Archive member has a non-directory parent: ' + name)
    return result


def inventory(framework):
    result = {}
    for path in [framework, *framework.rglob('*')]:
        name = path.relative_to(framework.parent).as_posix()
        mode = path.lstat().st_mode
        entry = {'mode': stat.S_IMODE(mode)}
        if path.is_symlink():
            target = os.readlink(path)
            require(not Path(target).is_absolute() and path.resolve(strict=True).is_relative_to(framework.resolve()),
                    'Framework link escapes its bundle: ' + name)
            entry.update(type='link', target=target)
        elif stat.S_ISREG(mode):
            entry.update(type='file', bytes=path.stat().st_size, sha256=digest(path))
        elif stat.S_ISDIR(mode):
            entry.update(type='directory')
        else:
            raise ValueError('Unsupported staged member: ' + name)
        result[name] = entry
    return result


def stage_framework(archive_path, destination, expected=None, pin=None):
    require(not destination.exists() and not destination.is_symlink(), 'Require a fresh framework destination')
    size, checksum = pin or (archive_path.stat().st_size, digest(archive_path))
    # Authenticate an anonymous, private fresh copy. Validation and extraction
    # share its held descriptor, never reopen the mutable public cache path.
    with tempfile.TemporaryFile(mode='w+b') as frozen:
        count = 0; value = hashlib.sha256()
        with archive_path.open('rb') as source:
            for block in iter(lambda: source.read(1024 * 1024), b''):
                count += len(block)
                require(count <= size, 'Archive snapshot exceeds authenticated size')
                value.update(block); frozen.write(block)
        require(count == size and value.hexdigest() == checksum, 'Archive snapshot differs from authenticated pin')
        frozen.flush()
        approved = archive_inventory(frozen)
        require(expected is None or approved == expected, 'Framework archive differs from approved inventory')
        expected = approved
        destination.mkdir(parents=True)
        frozen.seek(0)
        seen = set()
        with tarfile.open(fileobj=frozen, mode='r:xz') as archive:
            for member in archive:
                require(member.name in approved and member.name not in seen, 'Unapproved/duplicate extraction member')
                seen.add(member.name); entry = approved[member.name]
                require(member.mode & 0o777 == entry['mode'], 'Extraction mode differs from approved member')
                path = destination / member.name
                if entry['type'] == 'directory':
                    require(member.isdir(), 'Extraction type differs from approved directory')
                    path.mkdir(parents=True, exist_ok=True)
                elif entry['type'] == 'file':
                    require(member.isfile() and member.size == entry['bytes'], 'Extraction type/size differs from approved file')
                    path.parent.mkdir(parents=True, exist_ok=True)
                    remaining = entry['bytes']
                    with archive.extractfile(member) as source, path.open('xb') as output:
                        while remaining:
                            block = source.read(min(1024 * 1024, remaining))
                            require(bool(block), 'Truncated approved archive member')
                            output.write(block); remaining -= len(block)
                        require(not source.read(1), 'Approved archive member exceeds size')
                    path.chmod(entry['mode'])
                else:
                    require(member.issym() and member.linkname == entry['target'], 'Extraction link differs from approved member')
        require(seen == set(approved), 'Extraction omitted approved members')
    for name, entry in expected.items():
        if entry['type'] == 'link':
            path = destination / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to(entry['target'])
            # macOS applies the extractor's umask to the link itself. Restore
            # the authenticated mode without ever chmod'ing its target.
            if stat.S_IMODE(path.lstat().st_mode) != entry['mode'] and os.chmod in os.supports_follow_symlinks:
                os.chmod(path, entry['mode'], follow_symlinks=False)
    for name, entry in expected.items():
        if entry['type'] == 'directory':
            (destination / name).chmod(entry['mode'])
    require(inventory(destination / FRAMEWORK) == expected, 'Staged framework differs from archive')
    return expected


def inspect(command):
    result = subprocess.run(command, capture_output=True, text=True, timeout=60)
    return {'command': command, 'exit': result.returncode, 'output': result.stdout + result.stderr}


def signing_inventory(app, policy_bytes):
    framework = app / 'Contents/Frameworks' / FRAMEWORK
    version = framework / 'Versions' / VERSION
    helpers = version / 'Helpers'
    require({path.name for path in helpers.glob('*.app')} == set(HELPERS), 'Unknown/missing helper app role')
    require({path.name for path in helpers.iterdir() if path.is_file()} == TOOLS, 'Unknown/missing helper tool role')
    plan = []
    for library in sorted((version / 'Libraries').glob('*.dylib')):
        plan.append({'path': library.relative_to(app).as_posix(), 'role': 'library', 'hardenedRuntime': False, 'entitlements': {}})
    for name, entitlement in HELPERS.items():
        entitlements = {} if entitlement is None else plistlib.loads(policy_bytes[entitlement])
        require(entitlements == ({} if entitlement is None else {'com.apple.security.cs.allow-jit': True}), 'Unexpected helper signing policy')
        plan.append({'path': (helpers / name).relative_to(app).as_posix(), 'role': 'helper', 'hardenedRuntime': True, 'entitlements': entitlements})
    for name in sorted(TOOLS):
        plan.append({'path': (helpers / name).relative_to(app).as_posix(), 'role': 'tool', 'hardenedRuntime': True, 'entitlements': {}})
    plan.append({'path': framework.relative_to(app).as_posix(), 'role': 'framework', 'hardenedRuntime': False, 'entitlements': {}})
    # This is an inventory, not a signing command. The owner sandbox policy must
    # be qualified for this engine before runtime; never copy a permissive policy.
    plan.append({'path': '.', 'role': 'owner', 'hardenedRuntime': True,
                 'entitlements': None, 'entitlementsGate': 'Chromium owner sandbox compatibility remains unqualified; no entitlements applied.'})
    planned = set()
    for item in plan:
        path = app / item['path']
        if item['role'] in ('owner', 'helper'):
            info = plistlib.loads((path / 'Contents/Info.plist').read_bytes())
            path = path / 'Contents/MacOS' / info['CFBundleExecutable']
        elif item['role'] == 'framework':
            path = path / 'Versions' / VERSION / 'Chromium Framework'
        require(path.is_file(), 'Missing planned native image: ' + str(path))
        planned.add(path.relative_to(app).as_posix())
    actual = set()
    for path in app.rglob('*'):
        if path.is_file() and not path.is_symlink():
            with path.open('rb') as stream:
                if stream.read(4) in MACH_MAGICS:
                    actual.add(path.relative_to(app).as_posix())
    require(actual == planned, 'Native image has no reviewed signing role: ' + repr(actual ^ planned))
    return plan, sorted(actual)


def main():
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--engine-inputs', type=Path, required=True, help='Pinned retained engine input directory; no network used')
    parser.add_argument('--output', type=Path, default=root / '.build/chromium-preview', help='Fresh destination directory; never overwritten')
    parser.add_argument('--sdk', type=Path, help='Installed macOS SDK; defaults to xcrun selection')
    parser.add_argument('--optimize', action='store_true', help='Use -O instead of the faster unoptimized preview iteration build')
    args = parser.parse_args()
    engine_inputs = args.engine_inputs.resolve(strict=True)
    output = args.output.absolute()
    require(not output.exists() and not output.is_symlink(), 'Require a fresh preview output directory: ' + str(output))
    for name, (size, expected) in INPUTS.items():
        authenticate(engine_inputs / name, size, expected)
    # Authenticate the actual bytes used by the compiler and role inventory.
    # The shared cache paths can change after the initial preflight.
    header_bytes = pinned_bytes(engine_inputs, HEADER_INPUT)
    policy_bytes = {name: pinned_bytes(engine_inputs, 'references/launch-policy/' + name) for name in POLICY_INPUTS}
    archive = engine_inputs / 'ArdiaCore-659b17962c65.tar.xz'
    sdk = args.sdk.resolve(strict=True) if args.sdk else Path(subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip())
    require(sdk.is_dir(), 'Missing installed macOS SDK')
    entry = root / 'Sources/ChromiumPreview/main.swift'
    require(entry.is_file(), 'Missing dedicated Chromium preview entry point')
    consumer = sorted(path for path in (root / 'Sources/Browser').glob('*.swift') if path.name != 'main.swift')
    core = sorted((root / 'Sources/BrowserCore').glob('*.swift'))
    service_include = root / 'vendor/ardia-engine-services'
    require(digest(service_include / 'ac_engine.h') == SERVICE_HEADER_SHA256,
            'Public engine service ABI differs from authenticated source')
    resources = [root / 'LICENSE', root / 'scripts/Info.plist', root / 'scripts/Entitlements.plist',
                 *sorted((root / 'Sources/Browser/ReaderAssets').rglob('*')),
                 *sorted((root / 'Resources/WebsiteProtection').rglob('*'))]
    inputs = [Path(__file__).resolve(), entry, *core, *consumer,
              *sorted(service_include.glob('*')), *[path for path in resources if path.is_file()]]
    hashes = {str(path): digest(path) for path in inputs}
    hashes.update({str(engine_inputs / name): expected for name, (_, expected) in INPUTS.items()})
    output.mkdir(parents=True)
    build = output / 'compile'; include = build / 'include'
    include.mkdir(parents=True)
    imported_header = include / 'ArdiaCore.h'
    imported_header.write_bytes(header_bytes)
    authenticate(imported_header, *INPUTS[HEADER_INPUT])
    (include / 'module.modulemap').write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    hashes.update({str(path): digest(path) for path in include.iterdir()})
    app = output / 'AlcoveChromiumPreview.app'
    macos = app / 'Contents/MacOS'; macos.mkdir(parents=True)
    framework_parent = app / 'Contents/Frameworks'
    expected_framework = stage_framework(archive, framework_parent, pin=INPUTS['ArdiaCore-659b17962c65.tar.xz'])
    require(len(expected_framework) == 531, 'Pinned engine inventory has changed')
    image = framework_parent / FRAMEWORK / 'Versions' / VERSION / 'Chromium Framework'
    require(digest(image) == IMAGE_SHA256, 'Staged native engine image differs from pin')
    flags = ['-sdk', str(sdk), '-module-cache-path', str(build / 'cache'), '-target', 'arm64-apple-macosx14.0']
    optimization = '-O' if args.optimize else '-Onone'
    commands = [
        ['xcrun', 'swiftc', *flags, optimization, '-parse-as-library', '-whole-module-optimization', '-emit-object',
         '-emit-module', '-module-name', 'BrowserCore', *map(str, core), '-o', str(build / 'BrowserCore.o'),
         '-emit-module-path', str(build / 'BrowserCore.swiftmodule')],
        ['xcrun', 'swiftc', *flags, optimization, '-whole-module-optimization', '-I', str(build), '-I', str(include), '-I', str(service_include),
         '-F', str(framework_parent), '-framework', 'Chromium Framework',
         '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
         *map(str, consumer), str(entry), str(build / 'BrowserCore.o'), '-o', str(macos / 'AlcoveChromiumPreview')],
    ]
    exits = []
    for index, command in enumerate(commands):
        with (build / f'compile-{index}.log').open('w') as log:
            result = subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        exits.append(result.returncode)
        require(result.returncode == 0, f'Compiler failed; see {build / f"compile-{index}.log"}')
    binary = macos / 'AlcoveChromiumPreview'
    dependencies = inspect(['/usr/bin/otool', '-L', str(binary)])
    loads = inspect(['/usr/bin/otool', '-l', str(binary)])
    require(dependencies['exit'] == 0 and f'@executable_path/../Frameworks/{FRAMEWORK}/Versions/{VERSION}/Chromium Framework' in dependencies['output'],
            'Preview must link the actual pinned Chromium framework')
    require('libBrowserCore.dylib' not in dependencies['output'], 'BrowserCore must be statically linked')
    require(loads['exit'] == 0 and 'path @executable_path/../Frameworks ' in loads['output'], 'Missing bundle-relative framework rpath')
    symbols = subprocess.check_output(['/usr/bin/nm', '-a', str(binary)], text=True)
    require(all(value in symbols for value in ['ChromiumApplicationRuntime', 'ChromiumApplicationUIEvents', 'ChromiumPrimaryWindows']),
            'Preview lost actual native runtime/UI/window composition')
    app_resources = app / 'Contents/Resources'; app_resources.mkdir()
    shutil.copyfile(root / 'LICENSE', app_resources / 'Alcove-LICENSE.txt')
    shutil.copytree(root / 'Sources/Browser/ReaderAssets', app_resources / 'ReaderAssets')
    shutil.copytree(root / 'Resources/WebsiteProtection', app_resources / 'WebsiteProtection')
    shutil.copyfile(engine_inputs / 'references/NOTICE', app_resources / 'Ardia-NOTICE.txt')
    shutil.copyfile(engine_inputs / 'ArdiaCore-659b17962c65-source.tar.xz', app_resources / 'Ardia-engine-corresponding-source.tar.xz')
    for original, copied in [
        (engine_inputs / 'references/NOTICE', app_resources / 'Ardia-NOTICE.txt'),
        (engine_inputs / 'ArdiaCore-659b17962c65-source.tar.xz', app_resources / 'Ardia-engine-corresponding-source.tar.xz'),
    ]:
        require(digest(original) == digest(copied), 'Notice/source archive copy differs from authenticated input')
    # Preserve the current policy for review, without applying or relaxing it.
    shutil.copyfile(root / 'scripts/Entitlements.plist', output / 'owner-existing-sandbox.entitlements')
    info = plistlib.loads((root / 'scripts/Info.plist').read_bytes())
    info.update(CFBundleExecutable='AlcoveChromiumPreview', CFBundleIdentifier='dev.openbrowser.chromium-preview',
                CFBundleName='Alcove Chromium Preview', CFBundleDisplayName='Alcove Chromium Preview',
                NSPrincipalClass='BrowserCrApplication', AlcoveChromiumEngineSource=SOURCE,
                AlcovePreviewRuntimeQualified=False, AlcoveUpdateProduct='dev.openbrowser.chromium-preview',
                NSBluetoothAlwaysUsageDescription='Websites can request a Bluetooth device. Alcove lets you choose the device before connecting.',
                NSLocalNetworkUsageDescription='Alcove uses the local network to find casting devices and connect websites to devices you choose.',
                NSBonjourServices=['_googlecast._tcp'],
                NSLocationUsageDescription='Websites can request your location. Alcove asks before sharing it.',
                NSLocationWhenInUseUsageDescription='Websites can request your location. Alcove asks before sharing it.',
                NSAudioCaptureUsageDescription='Websites you share a tab, window or screen with may request its audio.')
    info.pop('CFBundleIconFile', None)
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info, sort_keys=True))
    (app_resources / 'Chromium-preview-inputs.json').write_text(json.dumps({
        'engineSource': SOURCE, 'engineVersion': VERSION,
        'upstreamSource': f'https://github.com/ardia-browser/ardia/tree/{SOURCE}',
        'notice': 'Ardia-NOTICE.txt', 'sourceArchive': 'Ardia-engine-corresponding-source.tar.xz',
        'runtimeQualified': False, 'distributionQualified': False,
    }, indent=2) + '\n')
    plan, native_images = signing_inventory(app, policy_bytes)
    signature = inspect(['/usr/bin/codesign', '--verify', '--strict', '--verbose=2', str(app)])
    require(signature['exit'] != 0, 'Unexpected sealed owner; inspect before changing signing assumptions')
    require(inventory(framework_parent / FRAMEWORK) == expected_framework, 'Vendor payload changed during build')
    require(all(path.is_file() and digest(path) == value for name, value in hashes.items() for path in [Path(name)]),
            'Compiler/packaging inputs changed during preview build')
    require(consumer == sorted(path for path in (root / 'Sources/Browser').glob('*.swift') if path.name != 'main.swift')
            and core == sorted((root / 'Sources/BrowserCore').glob('*.swift')), 'Compiler source membership changed during build')
    receipt = dict(app=str(app), engineSource=SOURCE, engineVersion=VERSION, sdk=str(sdk), optimization=optimization,
                   performanceQualified=False, releaseQualified=False, compilerExits=exits,
                   commands=commands, inputsSHA256=hashes, inputsUnchanged=True,
                   consumedVendorMetadataSHA256={
                       HEADER_INPUT: hashes[str(imported_header)],
                       **{'references/launch-policy/' + name: hashlib.sha256(data).hexdigest()
                          for name, data in policy_bytes.items()},
                   },
                   frameworkInventory=expected_framework, frameworkMembersMatched=531,
                   frameworkSHA256=IMAGE_SHA256, ownerSHA256=digest(binary),
                   consumerSourcesCount=len(consumer), dedicatedEntry=str(entry),
                   originalWebKitEntryExcluded=True, actualFrameworkLinked=True, browserCoreStaticallyLinked=True,
                   dependencies=dependencies, loadCommands=loads, signingOrderInventory=plan, nativeImages=native_images,
                   strictBundleSignature=signature, bundleCreated=True, bundleSealed=False,
                   codeSignaturesChanged=False, ownerSigningApplied=False, sandboxPolicyChanged=False,
                   runtimeProtectionChanged=False, nativeEngineExecuted=False, browserExecuted=False,
                   shippingArtifact=False, ordinaryUBOQualified=False,
                   nextGate='Qualify the Chromium owner sandbox policy and apply legitimate matching-Team signing/sealing to owner, framework and helper roles before disposable native runtime verification.')
    (output / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print(json.dumps({key: receipt[key] for key in ['app', 'compilerExits', 'frameworkMembersMatched',
        'consumerSourcesCount', 'actualFrameworkLinked', 'browserCoreStaticallyLinked', 'bundleSealed',
        'nativeEngineExecuted', 'nextGate']}, indent=2))


if __name__ == '__main__':
    main()
