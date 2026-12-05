#!/usr/bin/env python3
"""Obtain fixed public Chromium preview inputs; never execute upstream code."""
import argparse
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import tempfile
import urllib.request


HERE = Path(__file__).resolve().parent
MANIFEST = HERE / 'chromium-preview-inputs.json'


def builder():
    spec = importlib.util.spec_from_file_location('chromium_preview_builder', HERE / 'prepare-chromium-preview.py')
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def load_manifest():
    pins = builder()
    manifest = json.loads(MANIFEST.read_text())
    pins.require(manifest.get('schemaVersion') == 1 and manifest.get('engineSource') == pins.SOURCE
                 and manifest.get('engineVersion') == pins.VERSION, 'Wrong Chromium preview input manifest')
    records = manifest['inputs']
    pins.require(len(records) == len(pins.INPUTS) and len({item['path'] for item in records}) == len(records), 'Incomplete/duplicate input manifest')
    prefixes = ('https://github.com/ardia-browser/ardia/releases/download/engine-659b17962c65/',
                f'https://raw.githubusercontent.com/ardia-browser/ardia/{pins.SOURCE}/')
    for item in records:
        path = PurePosixPath(item['path'])
        pins.require(not path.is_absolute() and '..' not in path.parts and path.as_posix() == item['path']
                     and item['path'] in pins.INPUTS and (item['bytes'], item['sha256']) == pins.INPUTS[item['path']]
                     and item['url'].startswith(prefixes), 'Input manifest differs from authenticated builder pins')
    return records


def fetch_one(record, root):
    pins = builder()
    root = root.resolve()
    name = PurePosixPath(record['path'])
    pins.require(not name.is_absolute() and '..' not in name.parts, 'Unsafe cache input path')
    target = root / record['path']
    pins.require(not target.is_symlink() and target.parent.resolve().is_relative_to(root), 'Cache path escapes the selected directory')
    if target.exists():
        pins.authenticate(target, record['bytes'], record['sha256'])
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=target.parent, prefix=target.name + '.', delete=False) as output:
            temporary = Path(output.name)
            request = urllib.request.Request(record['url'], headers={'User-Agent': 'Alcove pinned Chromium preview input bootstrap'})
            count = 0
            with urllib.request.urlopen(request, timeout=45) as response:
                while block := response.read(1024 * 1024):
                    count += len(block)
                    pins.require(count <= record['bytes'], 'Download exceeds its authenticated size')
                    output.write(block)
        pins.authenticate(temporary, record['bytes'], record['sha256'])
        # A concurrent cache writer must not be overwritten. Publication uses a
        # same-directory hard link only after complete size/digest verification.
        os.link(temporary, target)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--destination', type=Path, default=HERE.parent / '.build/chromium-preview-inputs')
    parser.add_argument('--verify-only', action='store_true', help='Authenticate a populated cache without network requests or writes')
    args = parser.parse_args()
    records = load_manifest()
    root = args.destination.resolve()
    pins = builder()
    for record in records:
        if args.verify_only:
            pins.authenticate(root / record['path'], record['bytes'], record['sha256'])
        else:
            print('Authenticate/fetch ' + record['path'], flush=True)
            fetch_one(record, root)
    receipt = dict(engineSource=pins.SOURCE, engineVersion=pins.VERSION, complete=True,
                   manifestSHA256=pins.digest(MANIFEST), destination=str(root),
                   authenticatedInputs=[{'path': item['path'], 'url': item['url'], 'bytes': item['bytes'], 'sha256': item['sha256']} for item in records],
                   verifyOnly=args.verify_only, upstreamCodeExecuted=False, nativeEngineExecuted=False,
                   vendorSignaturesChanged=False)
    if not args.verify_only:
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(mode='w', dir=root, prefix='.public-input-receipt-', delete=False) as stream:
                temporary = Path(stream.name)
                json.dump(receipt, stream, indent=2); stream.write('\n')
            temporary.replace(root / 'public-input-receipt.json')
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)
    print(json.dumps(receipt, indent=2))


if __name__ == '__main__':
    main()
