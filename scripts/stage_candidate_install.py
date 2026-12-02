"""Stage this exact diagnostic build for ordinary installed-app testing."""
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import subprocess
import tarfile

from candidate_install_provenance import (REPOSITORY, RUN, SOURCE, WORKFLOW,
                                          read_receipt, require, select_artifacts, validate_inputs)


def source_inputs():
    if subprocess.run(['git', 'cat-file', '-e', SOURCE + '^{commit}'], capture_output=True).returncode:
        subprocess.run(['git', 'fetch', '--no-tags', '--depth=1',
                        'https://github.com/' + REPOSITORY + '.git', SOURCE],
                       check=True, capture_output=True, timeout=90)
    blob = subprocess.check_output(['git', 'archive', SOURCE], timeout=30)
    inputs = {}
    with tarfile.open(fileobj=io.BytesIO(blob)) as archive:
        for entry in archive.getmembers():
            if entry.isdir():
                continue
            path = PurePosixPath(entry.name)
            require(entry.isfile() and not path.is_absolute() and '..' not in path.parts
                    and entry.name not in inputs, 'Invalid pinned Git source member')
            inputs[entry.name] = hashlib.sha256(archive.extractfile(entry).read()).hexdigest()
    require(bool(inputs), 'Missing pinned Git source files')
    return inputs


def github(endpoint):
    return json.loads(subprocess.check_output(
        ['gh', 'api', '--hostname', 'github.com', 'repos/' + REPOSITORY + '/' + endpoint], timeout=90))


def download(metadata, destination):
    with destination.open('xb') as output:
        subprocess.run(['gh', 'api', '--hostname', 'github.com', 'repos/' + REPOSITORY
                        + '/actions/artifacts/' + str(metadata['id']) + '/zip'],
                       stdout=output, stderr=subprocess.PIPE, check=True, timeout=90)
    require(destination.stat().st_size == metadata['size_in_bytes'], 'Artifact length changed')
    require('sha256:' + hashlib.sha256(destination.read_bytes()).hexdigest() == metadata['digest'],
            'Artifact digest changed')


def main():
    # This is an installed-test path only. It never changes release eligibility.
    from release_package import stage_artifact
    run = github('actions/runs/' + str(RUN))
    listing = github('actions/runs/' + str(RUN) + '/artifacts?per_page=100')
    require(listing.get('total_count') == 2, 'Unexpected diagnostic artifact set')
    package, receipt_metadata = select_artifacts(run, listing.get('artifacts'))
    output = Path('.build/installed')
    require(not output.exists() and not output.is_symlink(), 'Installed staging path already exists')
    output.mkdir(parents=True)
    source_archive = output / 'source-receipt.zip'
    download(receipt_metadata, source_archive)
    source_receipt = read_receipt(source_archive.read_bytes(), receipt_metadata)
    validate_inputs(source_receipt, source_inputs())
    package_archive = output / 'artifact.zip'
    download(package, package_archive)
    version = '0.25.0'
    stage_artifact(package_archive, package, version, output / 'dist')
    subprocess.run(['bash', 'scripts/verify-preview-package.sh', str(output / 'dist')], check=True)
    unpacked = output / 'unpacked'
    unpacked.mkdir()
    zip_path = output / 'dist' / ('Alcove-' + version + '-universal-unsigned-preview.zip')
    subprocess.run(['ditto', '-x', '-k', str(zip_path), str(unpacked)], check=True)
    app = Path.home() / 'Applications' / 'Alcove.app'
    require(not app.exists() and not app.is_symlink(), 'Installed application path already exists')
    app.parent.mkdir(exist_ok=True)
    subprocess.run(['ditto', str(unpacked / 'Alcove.app'), str(app)], check=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', '--all-architectures', str(app)], check=True)
    executable = app / 'Contents/MacOS/Alcove'
    subprocess.run(['lipo', str(executable), '-verify_arch', 'arm64', 'x86_64'], check=True)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    require(info['CFBundleShortVersionString'] == version and info['CFBundleVersion'] == '37'
            and info['CFBundleIdentifier'] == 'dev.openbrowser.mac', 'Unexpected installed metadata')
    evidence = Path('.build/fullscreen/installed')
    evidence.mkdir(parents=True, exist_ok=True)
    record = {'artifact': package['id'], 'artifactDigest': package['digest'].removeprefix('sha256:'),
              'artifactBytes': package_archive.stat().st_size, 'source': SOURCE,
              'buildWorkflowSource': WORKFLOW, 'run': RUN, 'sourceReceiptArtifact': receipt_metadata['id'],
              'sourceReceiptDigest': receipt_metadata['digest'], 'sourceInputsMatched': len(source_receipt['inputs']),
              'version': version, 'build': info['CFBundleVersion'], 'bundleID': info['CFBundleIdentifier'],
              'appExecutableSHA256': hashlib.sha256(executable.read_bytes()).hexdigest(),
              'copyLocation': str(app), 'universalSignatureVerified': True,
              'publicationEligible': False,
              'quarantine': 'no attribute removed or settings changed; direct artifact copy is not a browser download'}
    (evidence / 'package-origin.json').write_text(json.dumps(record, indent=2) + '\n')
    with open(os.environ['GITHUB_ENV'], 'a') as environment:
        environment.write('ALCOVE_INSTALLED_APP=' + str(app) + '\nALCOVE_INSTALLED_EVIDENCE=' + str(evidence.resolve()) + '\n')
    print('Authenticated diagnostic package and ordinary installed app:', package['id'], SOURCE, version)


if __name__ == '__main__':
    main()
