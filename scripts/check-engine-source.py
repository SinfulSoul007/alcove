#!/usr/bin/env python3
"""Verify the Alcove engine patches against the locked public source files."""
import argparse
from contextlib import ExitStack, contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import stat
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request


REPO = Path(__file__).resolve().parents[1]
PACKAGE = 'engine/alcove'
PREVIEW_MANIFEST = 'scripts/chromium-preview-inputs.json'
UPSTREAM = '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
CHROMIUM = '158.0.8127.88'
PUBLIC_SOURCE = f'https://raw.githubusercontent.com/ardia-browser/ardia/{UPSTREAM}/'

CORE = 'engine/ardiacore/src/ardia/core/'
SERIES = 'engine/patches/series'
NAME = 'engine/patches/chromium-safe-storage-name.patch'
RECOVERY = CORE + 'ac_safe_storage.mm'
BRIDGE = 'engine/chromium/src/chrome/browser/ardia/'
EXTENSIONS = BRIDGE + 'ac_extensions.cc'
IDENTITY_PATCH = 'pre-start-engine-identity.patch'
IDENTITY_SOURCE = BRIDGE + 'ac_engine_identity.cc'
BRIDGE_BUILD = BRIDGE + 'BUILD.gn'
PUBLIC_HEADER = BRIDGE + 'public/ac_engine.h'
EXPORT_LIST = BRIDGE + 'ac_engine.exports'
FRAMEWORK_LAYER = 'engine/patches/chromium-ardia-layer.patch'
STORAGE_POLICIES = {
    'engine/patches/chromium-safe-storage-no-silent-reset.patch',
    'engine/patches/chromium-safe-storage-one-key-for-every-data-dir.patch',
    'engine/patches/chromium-pref-hash-safe-storage-key-change.patch',
}
PATCH_PATHS = {
    'alcove-safe-storage-namespace.patch': {NAME, RECOVERY, SERIES, 'docs/engine-build.md'},
    'extension-grant-eligibility.patch': {EXTENSIONS},
    IDENTITY_PATCH: {NAME, BRIDGE_BUILD, IDENTITY_SOURCE, PUBLIC_HEADER},
}
SOURCE_PATHS = set().union(*PATCH_PATHS.values(), STORAGE_POLICIES, {
    'engine/patches/series.py', 'engine/chromium/apply.sh', 'engine/engine-key.py',
    CORE + 'ac_safe_storage.h', CORE + 'ac_password_prompt.h', CORE + 'ac_password_prompt.mm',
    'scripts/agent/engine-build', EXPORT_LIST, FRAMEWORK_LAYER,
}) - {IDENTITY_SOURCE}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def path_parts(name):
    require(isinstance(name, str), 'Expected a relative POSIX input path')
    parts = name.split('/')
    require(all(part not in ('', '.', '..') and re.fullmatch(r'[A-Za-z0-9._-]+', part) for part in parts),
            'Unsafe input path component')
    return parts


def digest(data):
    return hashlib.sha256(data).hexdigest()


def hex_digest(value, length):
    return isinstance(value, str) and re.fullmatch(fr'[0-9a-f]{{{length}}}', value) is not None


def unique_object(entries):
    result = {}
    for name, value in entries:
        require(name not in result, 'Duplicate key in a manifest')
        result[name] = value
    return result


def object_from_json(data):
    value = json.loads(data, object_pairs_hook=unique_object)
    require(isinstance(value, dict), 'Expected a JSON object in the manifest')
    return value


@contextmanager
def open_regular(root, name):
    *parents, filename = path_parts(name)
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    with ExitStack() as descriptors:
        current = os.open(root, directory_flags)
        descriptors.callback(os.close, current)
        for part in parents:
            current = os.open(part, directory_flags, dir_fd=current)
            descriptors.callback(os.close, current)
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=current)
        with os.fdopen(fd, 'rb') as stream:
            require(stat.S_ISREG(os.fstat(stream.fileno()).st_mode), f'Expected a regular file for {name}')
            yield stream


def read_bounded(root, name, maximum):
    with open_regular(root, name) as stream:
        data = stream.read(maximum + 1)
    require(len(data) <= maximum, f'{name} exceeds its size limit')
    return data


def authenticate_source(name, record, data):
    require(len(data) == record['size'] and digest(data) == record['sha256'],
            f'Wrong source size or SHA-256 for {name}')
    blob = f'blob {len(data)}\0'.encode('ascii') + data
    require(hashlib.sha1(blob, usedforsecurity=False).hexdigest() == record['gitBlob'], f'Wrong Git blob for {name}')


def validate_lock(lock):
    require(lock.get('schemaVersion') == 1 and lock.get('upstreamCommit') == UPSTREAM
            and lock.get('chromiumVersion') == CHROMIUM, 'Wrong engine source lock version')
    require(hex_digest(lock.get('previewInputManifestSHA256'), 64), 'Wrong app pin manifest digest')
    sources = lock.get('sources')
    require(isinstance(sources, dict) and set(sources) == SOURCE_PATHS and len(sources) == 19,
            'Expected the 19 locked Ardia sources')
    for name, record in sources.items():
        path_parts(name)
        require(isinstance(record, dict) and record.get('source') == PUBLIC_SOURCE + name
                and type(record.get('size')) is int and 0 < record['size'] <= 200_000
                and hex_digest(record.get('gitBlob'), 40) and hex_digest(record.get('sha256'), 64),
                f'Invalid Ardia source lock for {name}')
    require(sum(record['size'] for record in sources.values()) <= 330_000, 'Locked source total exceeds its budget')
    patches = lock.get('patches')
    require(isinstance(patches, dict) and list(patches) == list(PATCH_PATHS), 'Wrong engine patch list or order')
    for name, record in patches.items():
        require(isinstance(record, dict) and type(record.get('bytes')) is int and 0 < record['bytes'] <= 24_000
                and hex_digest(record.get('sha256'), 64) and isinstance(record.get('postimages'), dict)
                and set(record['postimages']) == PATCH_PATHS[name]
                and all(hex_digest(value, 64) for value in record['postimages'].values()),
                f'Invalid patch lock for {name}')
    return lock


def preview_pins(data, lock):
    require(digest(data) == lock['previewInputManifestSHA256'], 'Current Chromium preview input manifest changed')
    manifest = object_from_json(data)
    records = manifest.get('inputs')
    require(manifest.get('schemaVersion') == 1 and manifest.get('engineSource') == UPSTREAM
            and manifest.get('engineVersion') == CHROMIUM and isinstance(records, list) and len(records) == 8,
            'Expected eight Chromium preview pins')
    seen = set()
    for record in records:
        require(isinstance(record, dict), 'Invalid Chromium preview pin')
        name = record.get('path')
        path_parts(name)
        require(name not in seen and type(record.get('bytes')) is int and 0 < record['bytes'] <= 110_000_000
                and hex_digest(record.get('sha256'), 64), f'Invalid Chromium preview pin for {name}')
        seen.add(name)
    return records


def verify_cache(root, pins):
    for pin in pins:
        name, expected = pin['path'], pin['bytes']
        with open_regular(root, name) as stream:
            require(os.fstat(stream.fileno()).st_size == expected, f'Wrong cached input size for {name}')
            remaining = expected
            hashed = hashlib.sha256()
            while remaining:
                block = stream.read(min(1024 * 1024, remaining))
                require(block, f'Truncated cached input {name}')
                hashed.update(block)
                remaining -= len(block)
            require(not stream.read(1) and hashed.hexdigest() == pin['sha256'],
                    f'Wrong cached input SHA-256 for {name}')


class RefuseRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def make_anonymous_opener():
    proxies = urllib.request.getproxies()
    if 'https' not in proxies and 'all' in proxies:
        proxies = {**proxies, 'https': proxies['all']}
    for scheme in ('http', 'https', 'all'):
        if value := proxies.get(scheme):
            proxy = urllib.parse.urlsplit(value if '://' in value else 'http://' + value)
            require(proxy.username is None and proxy.password is None,
                    'The public source fetch accepts anonymous proxies only')
    return urllib.request.build_opener(urllib.request.ProxyHandler(proxies), RefuseRedirect())


def download(opener, record):
    url, size = record['source'], record['size']
    request = urllib.request.Request(url, method='GET', headers={
        'User-Agent': 'Alcove engine source verifier',
        'Accept-Encoding': 'identity',
    })
    with opener.open(request, timeout=15) as response:
        require(response.status == 200 and response.geturl() == url, 'Source request did not return the locked URL')
        require(response.headers.get('Content-Encoding', 'identity') == 'identity', 'Unexpected source content encoding')
        length = response.headers.get('Content-Length')
        require(length is None or length == str(size), 'Unexpected public source content length')
        data = response.read(size + 1)
        require(len(data) == size, 'Unexpected public source byte count')
        return data


def collect_sources(records, source_tree):
    opener = make_anonymous_opener() if source_tree is None else None

    def timed_out(*_):
        raise TimeoutError('Public source fetch exceeded its 180 second deadline')

    if opener is not None:
        old_handler = signal.signal(signal.SIGALRM, timed_out)
        signal.setitimer(signal.ITIMER_REAL, 180)
    try:
        sources = {}
        for name, record in records.items():
            if opener is None:
                data = read_bounded(source_tree, name, record['size'])
            else:
                try:
                    data = download(opener, record)
                except OSError as error:
                    raise ValueError(f'Unable to fetch locked public source {name}: {error}') from None
            authenticate_source(name, record, data)
            sources[name] = data
        return sources
    finally:
        if opener is not None:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, old_handler)


def source_contracts(before, after):
    old_names, names = before[NAME].decode(), after[NAME].decode()
    renamed = old_names.replace('Ardia Safe Storage', 'Alcove Safe Storage').replace(
        '+const char kDefaultAccountName[] = "Ardia";', '+const char kDefaultAccountName[] = "Alcove";'
    ).replace('+// Ardia: its own item, not the one other Chromium builds share.',
              '+// Alcove uses a distinct Safe Storage item for its own profiles.')
    require(old_names != names and names == renamed, 'The macOS names must change only the unbranded namespace')
    old_recovery, recovery = before[RECOVERY].decode(), after[RECOVERY].decode()
    strings = r'@"(?:[^"\\]|\\.)*"'
    require('Alcove Safe Storage' in recovery and 'Ardia Safe Storage' not in recovery and 'ardia.dev' not in recovery
            and re.sub(strings, '@"text"', recovery) == re.sub(strings, '@"text"', old_recovery),
            'Recovery wording must match the Alcove item and preserve control flow')
    series_steps = lambda data: [line for line in data.splitlines() if not line.startswith(b'#')]
    require(series_steps(before[SERIES]) == series_steps(after[SERIES])
            and all(before[name] == after[name] for name in STORAGE_POLICIES),
            'The no-reset policy, one-key policy and patch order must remain unchanged')
    fields = ((b'      .Set("incognitoAccessAvailable", info.incognito_access.is_enabled)\n',
               b'      .Set("incognito", info.incognito_access.is_active)\n'),
              (b'      .Set("fileAccessAvailable", info.file_access.is_enabled)\n',
               b'      .Set("fileAccess", info.file_access.is_active)\n'))
    extension = before[EXTENSIONS]
    for new, existing in fields:
        require(extension.count(existing) == 1, 'The upstream extension active-state field changed')
        extension = extension.replace(existing, new + existing)
    require(extension == after[EXTENSIONS], 'Only the two catalogue eligibility fields may change')


def identity_contracts(before, after):
    nested = after[NAME].decode()
    require('#define ALCOVE_SAFE_STORAGE_SERVICE "Alcove Safe Storage"' in nested
            and '#define ALCOVE_SAFE_STORAGE_ACCOUNT "Alcove"' in nested
            and 'kDefaultServiceName[] = ALCOVE_SAFE_STORAGE_SERVICE;' in nested
            and 'kDefaultAccountName[] = ALCOVE_SAFE_STORAGE_ACCOUNT;' in nested
            and 'defined(ALLOW_RUNTIME_CONFIGURABLE_KEY_STORAGE)' in nested,
            'The shared identity names must be used by the fixed unbranded Keychain namespace')
    require(' const char kDefaultServiceName[] = "Chrome Safe Storage";' in nested
            and ' const char kDefaultAccountName[] = "Chrome";' in nested
            and all(before[name] == after[name] for name in STORAGE_POLICIES | {RECOVERY}),
            'The Google defaults, no-reset policies and recovery must be preserved')
    source = after[IDENTITY_SOURCE].decode()
    header = after[PUBLIC_HEADER].decode()
    require('sizeof(ac_engine_identity_v1_t) == 24' in source
            and 'ac_engine_read_identity_v1(' in header
            and 'ALCOVE_ENGINE_PRODUCT_ID' in source and 'ALCOVE_MAC_STORAGE_NAMESPACE' in source
            and 'ALCOVE_MAC_PROFILE_SCHEMA' in source
            and 'AC_ENGINE_IDENTITY_V1_UNSUPPORTED' in source,
            'The public fixed ABI must report the same compiled names and reject branded builds')
    require(('"ac_engine_identity.cc"' in after[BRIDGE_BUILD].decode())
            and after[EXPORT_LIST] == b'_ac_*\n'
            and b'//chrome/browser/ardia:exports' in after[FRAMEWORK_LAYER],
            'The native framework must retain the existing Mac C export path')


def git_apply(tree, patch, *options):
    # Isolate the temporary patch operation from any caller Git repository or config.
    environment = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
    environment.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                       GIT_CEILING_DIRECTORIES=str(tree.parent))
    subprocess.run(['git', 'apply', '--whitespace=error', *options, '--', str(patch)],
                   cwd=tree, env=environment, check=True, timeout=30)


def snapshot(tree, expected):
    found = set()
    for entry in tree.rglob('*'):
        require(not entry.is_symlink(), 'Unexpected link in temporary source staging')
        if entry.is_file():
            found.add(entry.relative_to(tree).as_posix())
    require(found == set(expected), 'Temporary compiler source file list was changed')
    return {name: read_bounded(tree, name, 200_000) for name in found}


def verify_patches(lock, sources, temp_parent):
    with tempfile.TemporaryDirectory(prefix='alcove-engine-source-', dir=temp_parent) as directory:
        root = Path(directory).resolve()
        tree = root / 'source'
        for name, data in sources.items():
            destination = tree / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
        expected = {name: digest(data) for name, data in sources.items()}
        patches = []
        applied = sources
        for name, record in lock['patches'].items():
            data = read_bounded(REPO, f'{PACKAGE}/patches/{name}', record['bytes'])
            require(len(data) == record['bytes'] and digest(data) == record['sha256'], f'Locked patch changed: {name}')
            patch = root / name
            patch.write_bytes(data)
            patches.append(patch)
            git_apply(tree, patch, '--check')
            git_apply(tree, patch)
            expected.update(record['postimages'])
            before_identity = applied
            applied = snapshot(tree, expected)
            require({name: digest(data) for name, data in applied.items()} == expected,
                    'Applied patch postimages differ from the reviewed source lock')
            if name == IDENTITY_PATCH:
                source_contracts(sources, before_identity)
                identity_contracts(before_identity, applied)
        for patch in reversed(patches):
            git_apply(tree, patch, '--reverse', '--check')
            git_apply(tree, patch, '--reverse')
        require(snapshot(tree, sources) == sources, 'Reverse application did not restore the exact upstream bytes')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--source-tree', type=Path, help='Read locked files from an exact Ardia source checkout offline')
    mode.add_argument('--fetch', action='store_true', help='Fetch only the 19 locked public Ardia files over HTTPS')
    parser.add_argument('--engine-inputs', type=Path, help='Also verify an existing directory of eight preview inputs')
    args = parser.parse_args()
    try:
        lock = validate_lock(object_from_json(read_bounded(REPO, f'{PACKAGE}/source-lock.json', 64_000)))
        pins = preview_pins(read_bounded(REPO, PREVIEW_MANIFEST, 64_000), lock)
        source_tree = args.source_tree.resolve(strict=True) if args.source_tree else None
        input_cache = args.engine_inputs.resolve(strict=True) if args.engine_inputs else None
        temp_parent = Path(os.environ.get('TMPDIR') or '/tmp').resolve(strict=True)
        require(all(not temp_parent.is_relative_to(root) for root in (REPO, source_tree, input_cache) if root is not None),
                'TMPDIR must be outside the repository and input trees')
        if input_cache is not None:
            verify_cache(input_cache, pins)
        sources = collect_sources(lock['sources'], source_tree)
        verify_patches(lock, sources, temp_parent)
        print(f'Authenticated {len(sources)} Ardia sources at {UPSTREAM}')
        print(f'Verified {len(lock["patches"])} source patches, their contracts, and exact reverse application')
        print('Verified the locked preview manifest for all eight current inputs')
        if input_cache is not None:
            print('Verified all eight cached preview input sizes and SHA-256 digests')
        print('Source verification only. Chromium build and native runtime qualification remain separate.')
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f'Engine source verification failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
