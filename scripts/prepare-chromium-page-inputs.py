"""Prepare authenticated compile-only Chromium inputs; never stage or run an app."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tarfile
import tempfile
import urllib.request

ARCHIVE_SHA256 = '4cfd922bd97d6857e1ff5ba0c081c4fd6d601c3c55fe9d9d744980bf094ede04'
ARCHIVE_BYTES = 104312916
HEADER_SHA256 = '230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d'
IMAGE_SHA256 = '654c69079880c5352f802fb1f854f679eaccf4a027d39366dd8bb730e5d3e4fb'
SOURCE = '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
VERSION = '158.0.8127.88'
ARCHIVE_URL = 'https://github.com/ardia-browser/ardia/releases/download/engine-659b17962c65/ArdiaCore-659b17962c65.tar.xz'
HEADER_URL = f'https://raw.githubusercontent.com/ardia-browser/ardia/{SOURCE}/engine/ardiacore/src/ardia/core/public/ArdiaCore.h'


def sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''): digest.update(block)
    return digest.hexdigest()


def download(url, destination, limit, digest, exact_bytes=None):
    if destination.exists():
        assert sha(destination) == digest
        return
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as output:
        temporary = Path(output.name); count = 0
        request = urllib.request.Request(url, headers={'User-Agent': 'Alcove pinned compile-input verifier'})
        with urllib.request.urlopen(request, timeout=45) as response:
            while True:
                block = response.read(1024 * 1024)
                if not block: break
                count += len(block)
                assert count <= limit, 'Input exceeds pinned size limit'
                output.write(block)
    assert exact_bytes is None or count == exact_bytes
    assert sha(temporary) == digest, 'Downloaded input differs from authenticated pin'
    temporary.replace(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--archive', type=Path, help='Use an existing pinned archive without network')
    parser.add_argument('--header', type=Path, help='Use an existing pinned header without network')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    out = root/'.build/chromium-page-inputs'; out.mkdir(parents=True, exist_ok=True)
    archive = args.archive.resolve(strict=True) if args.archive else out/'ArdiaCore.tar.xz'
    header = args.header.resolve(strict=True) if args.header else out/'ArdiaCore.h'
    if not args.archive: download(ARCHIVE_URL, archive, ARCHIVE_BYTES, ARCHIVE_SHA256, ARCHIVE_BYTES)
    if not args.header: download(HEADER_URL, header, 128 * 1024, HEADER_SHA256)
    assert archive.stat().st_size == ARCHIVE_BYTES and sha(archive) == ARCHIVE_SHA256
    assert sha(header) == HEADER_SHA256
    destination_header = out/'ArdiaCore.h'
    if header != destination_header: shutil.copyfile(header, destination_header)
    parent = out/'framework'; framework = parent/'Chromium Framework.framework'
    version = framework/'Versions'/VERSION; version.mkdir(parents=True, exist_ok=True)
    image = version/'Chromium Framework'
    # Extract exactly one pinned regular member to a fixed owned path. No archive
    # directory, filename or symlink is passed to extract()/extractall().
    member_name = f'Chromium Framework.framework/Versions/{VERSION}/Chromium Framework'
    with tarfile.open(archive, 'r:xz') as source:
        members = source.getmembers(); assert len(members) == 531
        matches = [entry for entry in members if entry.name == member_name]
        assert len(matches) == 1 and matches[0].isfile() and matches[0].size < 400 * 1024 * 1024
        with source.extractfile(matches[0]) as stream, image.open('wb') as output:
            shutil.copyfileobj(stream, output)
    assert sha(image) == IMAGE_SHA256
    for link, target in [(framework/'Versions/Current', VERSION), (framework/'Chromium Framework', 'Versions/Current/Chromium Framework')]:
        if link.is_symlink(): assert link.readlink() == Path(target)
        else:
            assert not link.exists(); link.symlink_to(target)
    record = dict(engineSource=SOURCE, archiveSHA256=ARCHIVE_SHA256, headerSHA256=HEADER_SHA256,
        imageSHA256=IMAGE_SHA256, header=str(destination_header), frameworkParent=str(parent),
        extractedRegularMembers=1, originalImageBytesUnchanged=True, archiveLinksExtracted=False,
        completeFrameworkStaged=False, engineExecuted=False, shippingArtifact=False)
    (out/'receipt.json').write_text(json.dumps(record, indent=2)+'\n')
    print(json.dumps(record, indent=2))


if __name__ == '__main__':
    main()
