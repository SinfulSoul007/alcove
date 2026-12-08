#!/usr/bin/env python3
"""Verify separately approved derived Chromium inputs without building or launching them."""
import argparse
from contextlib import contextmanager
import hashlib
import importlib.util
import json
from pathlib import Path, PurePosixPath
import plistlib
import posixpath
import re
import subprocess
import sys
import tarfile
import tempfile
from typing import NamedTuple


REPO = Path(__file__).resolve().parents[1]


def load_repo_script(filename):
    path = REPO / 'scripts' / filename
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PREVIEW = load_repo_script('prepare-chromium-preview.py')
HOSTED = load_repo_script('build-hosted-derived-engine.py')
SOURCE = load_repo_script('check-engine-source.py')
require = SOURCE.require
FRAMEWORK_ARCHIVE = 'derived-framework.tar.xz'
FRAMEWORK_INVENTORY = 'framework-inventory.json'
PUBLISHER_RECEIPT = 'corresponding-source-receipt.json'
SOURCE_LOCK = 'source/source-lock.json'
OBJC_HEADER = 'ArdiaCore.h'
C_HEADER = 'ac_engine.h'
FILE_LIMITS = {
    FRAMEWORK_ARCHIVE: HOSTED.MAX_FRAMEWORK_BYTES,
    FRAMEWORK_INVENTORY: 2 * 1024 * 1024,
    PUBLISHER_RECEIPT: 2 * 1024 * 1024,
    OBJC_HEADER: 512 * 1024,
    C_HEADER: 512 * 1024,
    'source/' + HOSTED.SOURCE_ARCHIVE: PREVIEW.INPUTS[HOSTED.SOURCE_ARCHIVE][0],
    'source/derived-ardia-source.tar.gz': HOSTED.MAX_DERIVED_SOURCE_BYTES,
    SOURCE_LOCK: 64_000,
    **{'source/' + name: 24_000 for name in HOSTED.PATCHES},
    **{name: 2 * 1024 * 1024 for name in (
        'Ardia-LICENSE.txt', 'Ardia-NOTICE.txt', 'Chromium-LICENSE.txt',
        'gclient-config.txt', 'dependency-revisions.json', 'cipd-installed.json',
        'args.gn', 'selected-exports.txt',
    )},
}
REQUIRED_EXPORTS = {
    '_ArdiaCoreMain', '_OBJC_CLASS_$_ArdiaCoreEngine',
    '_OBJC_CLASS_$_ArdiaCoreTab', '_OBJC_CLASS_$_ArdiaCoreWindow',
    '_ac_engine_read_identity_v1', '_ac_engine_set_event_sink',
    '_ac_downloads_list', '_ac_downloads_command',
    '_ac_extensions_list', '_ac_extensions_set_enabled', '_ac_extensions_configure',
    '_ac_extensions_reload', '_ac_extensions_uninstall', '_ac_extensions_install',
    '_ac_extensions_install_crx',
}


def check_pin(pin, maximum, name):
    require(isinstance(pin, dict) and set(pin) == {'bytes', 'sha256'}
            and type(pin['bytes']) is int and 0 < pin['bytes'] <= maximum
            and SOURCE.hex_digest(pin['sha256'], 64), 'Invalid approved pin for ' + name)


def read_approval(path, expected_sha256):
    raw = SOURCE.read_bounded(path.parent, path.name, 64_000)
    require(SOURCE.hex_digest(expected_sha256, 64) and SOURCE.digest(raw) == expected_sha256,
            'Derived approval SHA-256 differs from the separately supplied digest')
    approval = SOURCE.object_from_json(raw)
    require(set(approval) == {'schemaVersion', 'provenance', 'image', 'files'}
            and type(approval['schemaVersion']) is int and approval['schemaVersion'] == 1,
            'Invalid derived approval schema')
    provenance = approval['provenance']
    require(isinstance(provenance, dict) and set(provenance) == {
        'sourceCommit', 'derivedCommit', 'engineKey', 'runID', 'runAttempt', 'artifactID', 'artifactSHA256',
    }, 'Invalid approved artifact provenance')
    require(all(SOURCE.hex_digest(provenance[name], 40) for name in ('sourceCommit', 'derivedCommit', 'engineKey'))
            and all(type(provenance[name]) is int and provenance[name] > 0
                    for name in ('runID', 'runAttempt', 'artifactID'))
            and SOURCE.hex_digest(provenance['artifactSHA256'], 64), 'Invalid approved artifact identity')
    require(isinstance(approval['files'], dict) and set(approval['files']) == set(FILE_LIMITS),
            'Unexpected input paths in the approved derived manifest')
    for name, maximum in FILE_LIMITS.items():
        check_pin(approval['files'][name], maximum, name)
    check_pin(approval['image'], 400 * 1024 * 1024, 'framework native image')
    return approval


def copy_approved(bundle, snapshot, name, pin):
    destination = snapshot / name
    destination.parent.mkdir(parents=True, exist_ok=True)
    value = hashlib.sha256()
    count = 0
    with SOURCE.open_regular(bundle, name) as source, destination.open('xb') as output:
        try:
            while block := source.read(min(1024 * 1024, pin['bytes'] - count + 1)):
                count += len(block)
                require(count <= pin['bytes'], 'Derived input exceeds its approved bytes: ' + name)
                value.update(block)
                output.write(block)
            require(count == pin['bytes'] and value.hexdigest() == pin['sha256'],
                    'Derived input does not match its approved pin: ' + name)
        except (OSError, ValueError):
            destination.unlink()
            raise


def checked_source_lock(snapshot, approval):
    data = (snapshot / SOURCE_LOCK).read_bytes()
    require(data == SOURCE.read_bounded(REPO, 'engine/alcove/source-lock.json', FILE_LIMITS[SOURCE_LOCK]),
            'Derived source lock differs from this source package')
    lock = SOURCE.validate_lock(SOURCE.object_from_json(data))
    require(set(lock['patches']) == set(HOSTED.PATCHES), 'Derived outer patch list differs from the publisher')
    files = approval['files']
    for name, record in lock['patches'].items():
        require(files['source/' + name] == {'bytes': record['bytes'], 'sha256': record['sha256']},
                'Derived outer patch differs from the source lock: ' + name)
    for name, retained in ((OBJC_HEADER, PREVIEW.HEADER_INPUT), ('source/' + HOSTED.SOURCE_ARCHIVE, HOSTED.SOURCE_ARCHIVE)):
        size, checksum = PREVIEW.INPUTS[retained]
        require(files[name] == {'bytes': size, 'sha256': checksum},
                'Derived package changed an unchanged source input: ' + name)
    expected_c_header = lock['patches'][SOURCE.IDENTITY_PATCH]['postimages'][SOURCE.PUBLIC_HEADER]
    require(files[C_HEADER]['sha256'] == expected_c_header,
            'Derived public C header differs from the locked additive ABI')

    return lock


def check_receipt(snapshot, approval):
    lock = checked_source_lock(snapshot, approval)
    receipt = SOURCE.object_from_json((snapshot / PUBLISHER_RECEIPT).read_bytes())
    provenance = approval['provenance']
    require(receipt['schema'] == 1 and receipt['phase'] == 'full' and receipt['status'] == 'linked-and-packaged'
            and receipt['source'] == provenance['sourceCommit'] and HOSTED.qualification(receipt['runtime']),
            'Publisher receipt does not match the expected successful hosted build')
    check_published_inputs(receipt, approval, lock)
    return receipt


def check_published_inputs(receipt, approval, lock):
    files = approval['files']
    provenance = approval['provenance']
    require(receipt['checkouts']['ardia']['commit'] == HOSTED.ARDIA_COMMIT
            and receipt['checkouts']['chromium']['commit'] == HOSTED.CHROMIUM_COMMIT,
            'Publisher receipt source checkouts differ from the engine pins')
    derived = receipt['derivedSource']
    postimages = {}
    for record in lock['patches'].values():
        postimages.update(record['postimages'])
    require(derived['commit'] == provenance['derivedCommit'] and derived['engineKey'] == provenance['engineKey']
            and derived['engineKey'] != derived['baseEngineKey'] and derived['patchPostimages'] == postimages
            and derived['sourceLockSHA256'] == files[SOURCE_LOCK]['sha256'],
            'Derived commit, key or source-lock evidence does not match approval')
    require(receipt['publishedSources'] == {name: pin for name,pin in files.items() if name.startswith('source/')},
            'Published corresponding source does not match the approved set')
    header_hashes = {header: files[header]['sha256'] for header in (OBJC_HEADER, C_HEADER)}
    require(receipt['publishedArchive'] == {
        'file': FRAMEWORK_ARCHIVE, **files[FRAMEWORK_ARCHIVE], 'matchingHeaders': header_hashes,
    }, 'Published archive or headers do not match the approved set')
    image = receipt['image']
    require(image['architecture'] == 'arm64'
            and {key: image[key] for key in ('bytes', 'sha256')} == approval['image'],
            'Published framework image does not match the approved ARM64 image')


def check_corresponding_source(snapshot, approval):
    paths = {
        'engine/ardiacore/src/ardia/core/public/ArdiaCore.h': approval['files'][OBJC_HEADER],
        SOURCE.PUBLIC_HEADER: approval['files'][C_HEADER],
        'LICENSE': approval['files']['Ardia-LICENSE.txt'],
        'NOTICE': approval['files']['Ardia-NOTICE.txt'],
    }
    for name in PREVIEW.POLICY_INPUTS:
        size, checksum = PREVIEW.INPUTS['references/launch-policy/' + name]
        paths['packages/ardiacore/scripts/signing/' + name] = {'bytes': size, 'sha256': checksum}
    expected = {'derived-ardia-source/' + name: pin for name, pin in paths.items()}
    seen = set()
    policies = {}
    with tarfile.open(snapshot / 'source/derived-ardia-source.tar.gz', 'r:gz') as archive:
        for member in archive:
            pin = expected.get(member.name)
            if pin is None:
                continue
            require(member.name not in seen and member.isfile() and member.size == pin['bytes'],
                    'Invalid corresponding source member: ' + member.name)
            with archive.extractfile(member) as stream:
                data = stream.read(pin['bytes'] + 1)
            require(len(data) == pin['bytes'] and SOURCE.digest(data) == pin['sha256'],
                    'Corresponding source member differs from approval: ' + member.name)
            seen.add(member.name)
            if PurePosixPath(member.name).name in PREVIEW.POLICY_INPUTS:
                policies[PurePosixPath(member.name).name] = data
        require(archive.pax_headers.get('comment') == approval['provenance']['derivedCommit'],
                'Corresponding source archive does not identify the approved Git commit')
    require(seen == set(expected), 'Corresponding source headers, notices or helper policies are missing')
    return policies


def check_archive_limits(path):
    names = set()
    expanded_bytes = 0
    with tarfile.open(path, 'r:xz') as archive:
        for member in archive:
            name = PurePosixPath(member.name)
            require(name.parts and name.parts[0] == PREVIEW.FRAMEWORK and not name.is_absolute()
                    and '..' not in name.parts and name.as_posix() == member.name and name not in names,
                    'Unsafe or duplicate derived framework archive entry: ' + member.name)
            names.add(name)
            require(len(names) <= 4096 and (member.isfile() or member.isdir() or member.issym()),
                    'Unsupported or excessive derived archive membership')
            expanded_bytes += member.size
            require(0 <= member.size <= 400 * 1024 * 1024 and expanded_bytes <= 2 * 1024**3,
                    'Derived framework exceeds the bounded expanded size')
            if member.issym():
                target = PurePosixPath(member.linkname)
                resolved = PurePosixPath(posixpath.normpath(str(name.parent / target)))
                require(not target.is_absolute() and resolved.parts and resolved.parts[0] == PREVIEW.FRAMEWORK,
                        'Derived framework link escapes the bundle: ' + member.name)


def published_inventory(typed):
    result = {}
    for name, item in typed.items():
        relative = PurePosixPath(name).relative_to(PREVIEW.FRAMEWORK).as_posix()
        if item['type'] == 'file':
            result[relative] = {'bytes': item['bytes'], 'sha256': item['sha256']}
        if item['type'] == 'link':
            result[relative] = {'link': item['target']}
    return result


def check_inventory(typed, published):
    require(published_inventory(typed) == published, 'Derived framework differs from the publisher inventory')


def versioned_image(framework):
    return framework / 'Versions' / HOSTED.CHROMIUM / 'Chromium Framework'


def framework_roles(framework):
    image = versioned_image(framework)
    version = image.parent
    current = framework / 'Versions/Current'
    alias = framework / 'Chromium Framework'
    require(current.is_symlink() and current.resolve(strict=True) == version
            and alias.is_symlink() and alias.resolve(strict=True) == image
            and image.is_file() and image.resolve(strict=True) == image, 'Invalid derived framework version links')
    helpers = version / 'Helpers'
    require(helpers.is_dir() and helpers.resolve(strict=True) == helpers
            and {path.name for path in helpers.iterdir()} == set(PREVIEW.HELPERS) | PREVIEW.TOOLS,
            'Derived framework has unknown or missing helper roles')
    for name in ('Helpers', 'Libraries', 'Resources'):
        directory = version / name
        link = framework / name
        require(directory.is_dir() and directory.resolve(strict=True) == directory
                and link.is_symlink() and link.resolve(strict=True) == directory,
                'Invalid derived framework component: ' + name)
    roles = {image, *(helpers / name for name in PREVIEW.TOOLS)}
    for name in PREVIEW.HELPERS:
        contents = helpers / name / 'Contents'
        info = contents / 'Info.plist'
        require(info.is_file() and info.resolve(strict=True) == info, 'Invalid derived helper plist: ' + name)
        with info.open('rb') as data:
            raw = data.read(512 * 1024 + 1)
        require(len(raw) <= 512 * 1024, 'Oversized derived helper plist: ' + name)
        info_values = plistlib.loads(raw)
        executable = info_values.get('CFBundleExecutable') if isinstance(info_values, dict) else None
        require(executable == name.removesuffix('.app'), 'Invalid derived helper executable: ' + name)
        roles.add(contents / 'MacOS' / executable)
    require(all(path.is_file() and path.stat().st_mode & 0o111 for path in roles),
            'Missing executable permission for a derived framework or helper role')
    libraries = version / 'Libraries'
    roles.update(libraries.glob('*.dylib'))
    require(all(path.is_file() and path.resolve(strict=True) == path for path in roles),
            'Missing or unsafe derived framework native image path')
    return roles


def check_exports(output):
    # dyld_info -exports prints an offset followed by the symbol as a field.
    names = {line.split()[1] for line in output.splitlines()
             if len(line.split()) >= 2 and re.fullmatch(r'0x[0-9a-fA-F]+', line.split()[0])}
    missing = sorted(REQUIRED_EXPORTS - names)
    require(not missing, 'Derived framework is missing exact host exports: ' + ', '.join(missing))
    return names


def inspect_framework(framework, roles):
    actual = set()
    for path in framework.rglob('*'):
        if path.is_file() and not path.is_symlink():
            with path.open('rb') as stream:
                if stream.read(4) in PREVIEW.MACH_MAGICS:
                    actual.add(path)
    require(actual == roles, 'Derived framework has an unreviewed native image role')
    for path in sorted(roles):
        archs = PREVIEW.inspect(['/usr/bin/xcrun', 'lipo', '-archs', str(path)])
        require(archs['exit'] == 0 and archs['output'].split() == ['arm64'],
                'Derived native image must be ARM64: ' + path.name)
    image = versioned_image(framework)
    install_name = PREVIEW.inspect(['/usr/bin/otool', '-D', str(image)])
    relative = image.relative_to(framework.parent).as_posix()
    expected = '@executable_path/../Frameworks/' + relative
    require(install_name['exit'] == 0 and expected in install_name['output'].splitlines(),
            'Unexpected derived framework install name')
    exports = PREVIEW.inspect(['/usr/bin/xcrun', 'dyld_info', '-exports', str(image)])
    require(exports['exit'] == 0, 'Could not read actual derived framework exports')
    return check_exports(exports['output'])


class VerifiedInputs(NamedTuple):
    snapshot: Path
    framework: Path
    inventory: dict
    policies: dict
    exports: set
    report: dict


def verified_inputs(bundle, approval, inspect_macho):
    def check_hosted(snapshot, approved):
        check_receipt(snapshot, approved)
        return {}

    return _verified_inputs(bundle, approval, inspect_macho, check_hosted)


@contextmanager
def _verified_inputs(bundle, approval, inspect_macho, check_publisher):
    # Package consumers keep this owner alive through every copy and compiler
    # invocation. They never reopen the supplied artifact paths after approval.
    with tempfile.TemporaryDirectory(prefix='alcove-derived-inputs-') as directory:
        snapshot = Path(directory).resolve()
        for name, pin in approval['files'].items():
            copy_approved(bundle, snapshot, name, pin)
        details = check_publisher(snapshot, approval)
        policies = check_corresponding_source(snapshot, approval)
        archive = snapshot / FRAMEWORK_ARCHIVE
        check_archive_limits(archive)
        pin = approval['files'][FRAMEWORK_ARCHIVE]
        typed = PREVIEW.stage_framework(archive, snapshot / 'Frameworks', pin=(pin['bytes'], pin['sha256']))
        published = SOURCE.object_from_json((snapshot / FRAMEWORK_INVENTORY).read_bytes())
        check_inventory(typed, published)
        framework = snapshot / 'Frameworks' / PREVIEW.FRAMEWORK
        image = versioned_image(framework)
        roles = framework_roles(framework)
        require({'bytes': image.stat().st_size, 'sha256': PREVIEW.digest(image)} == approval['image'],
                'Actual derived framework image differs from approval')
        exports = inspect_framework(framework, roles) if inspect_macho else set()
        report = {
            'approvedArtifact': approval['provenance'],
            'verifiedInputs': len(approval['files']),
            'typedFrameworkMembers': len(typed),
            'frameworkImage': approval['image'],
            'reviewedRolePaths': sorted(path.relative_to(framework).as_posix() for path in roles),
            'machoInspection': 'passed' if inspect_macho else 'not-requested',
            'runtimeQualified': False,
        }
        yield VerifiedInputs(snapshot, framework, typed, policies, exports, report | details)


def verify(bundle, approval, inspect_macho):
    with verified_inputs(bundle, approval, inspect_macho) as verified:
        return verified.report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--derived-inputs', type=Path, required=True)
    parser.add_argument('--approval-manifest', type=Path, required=True)
    parser.add_argument('--approval-sha256', required=True)
    parser.add_argument('--inspect-macho', action='store_true', help='Inspect the actual staged images with macOS tools')
    args = parser.parse_args()
    try:
        approval = read_approval(args.approval_manifest.absolute(), args.approval_sha256)
        report = verify(args.derived_inputs.absolute(), approval, args.inspect_macho)
    except (OSError, ValueError, TypeError, KeyError, tarfile.TarError,
            plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f'Derived Chromium input verification failed: {error}', file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
