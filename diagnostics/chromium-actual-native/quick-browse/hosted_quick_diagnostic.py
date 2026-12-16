#!/usr/bin/env python3
"""Authenticate a reviewed hosted engine artifact and run one fixed native diagnostic."""
import argparse
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
from typing import NamedTuple
import urllib.error
import urllib.parse
import urllib.request
import zipfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
BUNDLE_DIRECTORY = 'alcove-engine-source-build-bundle'
ZIP_LIMIT = 512 * 1024 * 1024
JSON_LIMIT = 2 * 1024 * 1024
API = 'https://api.github.com'
FIXTURE_SHA = '94516a53497f8cd951bcbee9260c70d158fdfdc6e4242879d91063143390f605'
GUARD_SHA = 'ce979f58f51248865f326adbefe7e00d5d905d20d6a500213da8b9536f1e94e0'
LOOPBACK_SHA = '83ed97ddfec5ed6638d9a8f54853f058a8112f4767751712a911fb00d432d71a'
UBLOCK_DIR = REPO / 'diagnostics/original-ublock-native'
CORE_SMOKE_DIR = REPO / 'diagnostics/chromium-actual-native/core-smoke'
CORE_SMOKE_LOOPBACK_SHA = 'ff6585578545d6da86484cbbff0469ba3370b208be1ec82678e8f58ec4501d58'
SIDEBAR_MOTION_DIR = REPO / 'diagnostics/chromium-actual-native/sidebar-motion'
SIDEBAR_MOTION_LOOPBACK_SHA = '7b22fc4bc5a815ad60be2d16570d3d576cf59419d4aacf6931a8c7773c4b6a0a'
SIDEBAR_MOTION_ARCHIVE = 'sidebar-motion-capture.zip'


class Recipe(NamedTuple):
    name: str
    preparer: Path
    runner: Path
    loopback: Path
    loopback_sha: str
    compile_options: tuple[str, ...]
    runtime_timeout: int
    evidence_files: tuple[str, ...]
    runtime_options: tuple[str, ...] = ()


RECIPES = {
    'engine-derived-quick-diagnostic': Recipe(
        'quick', HERE / 'prepare-quick-fixture.py', HERE / 'run-quick-fixture.py', HERE / 'loopback_quick_fixture.py',
        LOOPBACK_SHA, ('--repo', str(REPO), '--fixture-sha256', FIXTURE_SHA, '--runtime-guard-sha256', GUARD_SHA), 395,
        ('loopback.log', 'native-diagnostic.json', 'create.json', 'resume.json', 'create-process.json',
         'resume-process.json', 'create-start.log', 'create-tail.log', 'resume-start.log', 'resume-tail.log')),
    'engine-derived-ublock-diagnostic': Recipe(
        'original-ublock', UBLOCK_DIR / 'prepare-ublock-fixture.py', UBLOCK_DIR / 'run-ublock-fixture.py',
        UBLOCK_DIR / 'loopback_ublock.py', '15220fc209918dc07cd4d6ffbf924bd41afb44c73c90b3e3aade4a9a856e32cd', (), 900,
        ('native-diagnostic.json', 'native-original-ublock.json', 'loopback-requests.json',
         'owner-start.log', 'owner-tail.log', 'loopback-start.log', 'loopback-tail.log')),
    'engine-derived-core-smoke': Recipe(
        'core-smoke', UBLOCK_DIR / 'prepare-ublock-fixture.py', UBLOCK_DIR / 'run-ublock-fixture.py',
        CORE_SMOKE_DIR / 'loopback_core_smoke.py', CORE_SMOKE_LOOPBACK_SHA, ('--core-smoke',), 235,
        ('native-diagnostic.json', 'native-core-smoke.json', 'loopback-requests.json',
         'owner-start.log', 'owner-tail.log', 'loopback-start.log', 'loopback-tail.log'), ('--core-smoke',)),
    'engine-derived-sidebar-motion': Recipe(
        'sidebar-motion', UBLOCK_DIR / 'prepare-ublock-fixture.py', SIDEBAR_MOTION_DIR / 'run-sidebar-motion-fixture.py',
        SIDEBAR_MOTION_DIR / 'loopback_sidebar_motion.py', SIDEBAR_MOTION_LOOPBACK_SHA, ('--sidebar-motion',), 235,
        ('native-diagnostic.json', 'loopback-requests.json', 'owner-start.log', 'owner-tail.log',
         'loopback-start.log', 'loopback-tail.log')),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def select_recipe(suite):
    require(suite in RECIPES, 'Select one of the fixed hosted diagnostic suites')
    return RECIPES[suite]


def prepare_command(recipe, source, engine, manifest, approved_sha, sdk, build):
    return [sys.executable, '-B', str(recipe.preparer), '--app-source-commit', source,
            '--derived-inputs', str(engine), '--approval-manifest', str(manifest), '--approval-sha256', approved_sha,
            '--sdk', sdk, '--output', str(build), *recipe.compile_options]


def runtime_command(recipe, package, receipt_sha, evidence):
    return [sys.executable, '-B', str(recipe.runner), '--receipt', str(package), '--receipt-sha256', receipt_sha,
            '--loopback-sha256', recipe.loopback_sha, '--evidence', str(evidence), *recipe.runtime_options]


def diagnostic_environment():
    allow = ('PATH', 'HOME', 'TMPDIR', 'USER', 'LOGNAME', 'LANG', 'DEVELOPER_DIR', 'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT',
             'RUNNER_OS', 'RUNNER_TEMP')
    return {name: os.environ[name] for name in allow if name in os.environ}


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def bounded_approval(encoded, reviewed_sha):
    require(re.fullmatch(r'[0-9a-f]{64}', reviewed_sha) is not None, 'Supply the independently reviewed manifest SHA-256')
    require(0 < len(encoded) <= 85336, 'Missing or oversized base64 approval')
    raw = base64.b64decode(encoded, validate=True)
    require(0 < len(raw) <= 64000 and hashlib.sha256(raw).hexdigest() == reviewed_sha,
            'Approval bytes do not match the independently reviewed SHA-256')
    return raw


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        return None


def api_request(path, token):
    return urllib.request.Request(API + path, headers={'Authorization': 'Bearer ' + token,
        'Accept': 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28'})


def api_json(opener, path, token):
    with opener.open(api_request(path, token), timeout=20) as response:
        data = response.read(JSON_LIMIT + 1)
    require(len(data) <= JSON_LIMIT, 'GitHub metadata exceeds the diagnostic bound')
    return json.loads(data)


def artifact_location(opener, path, token):
    try:
        with opener.open(api_request(path + '/zip', token), timeout=20):
            raise ValueError('GitHub did not return the expected artifact redirect')
    except urllib.error.HTTPError as response:
        with response:
            require(response.code == 302, f'GitHub artifact download returned HTTP {response.code}')
            location = response.headers.get('Location', '')
    try:
        url = urllib.parse.urlsplit(location)
        valid = url.scheme == 'https' and url.hostname and not url.username and not url.password and not url.fragment
    except ValueError:
        valid = False
    require(valid, 'GitHub artifact redirect was not an HTTPS download location')
    return location


def checked_origin(provenance, repository_id, run, jobs, artifact):
    run_id, attempt, source = (provenance[name] for name in ('runID', 'runAttempt', 'sourceCommit'))
    require(run['id'] == run_id and run['run_attempt'] == attempt and run['head_sha'] == source and
            run['repository']['id'] == run['head_repository']['id'] == repository_id and
            run['path'] == '.github/workflows/ci.yml' and run['event'] == 'workflow_dispatch' and
            run['status'] == 'completed' and run['conclusion'] == 'success', 'Approved source run attempt is not the successful repository CI attempt')
    require(jobs['total_count'] == len(jobs['jobs']) <= 100, 'Producer job list is incomplete')
    producers = [job for job in jobs['jobs'] if job['name'] == 'Derived Chromium source build (full)']
    require(len(producers) == 1, 'Approved attempt lacks exactly one full engine build job')
    job = producers[0]
    require(job['run_id'] == run_id and job['run_attempt'] == attempt and job['head_sha'] == source and
            job['status'] == 'completed' and job['conclusion'] == 'success' and 'macos-26' in job['labels'] and
            'self-hosted' not in job['labels'], 'Full engine job does not match the approved hosted source attempt')
    successful = {step['name'] for step in job['steps'] if step['conclusion'] == 'success'}
    require({'Verify checkout and build the isolated source tree',
             'Verify exact checkout and tracked bytes after the build'} <= successful and
            sum(step['conclusion'] == 'success' and step['name'].startswith('Run actions/upload-artifact@')
                for step in job['steps']) >= 2, 'Full engine job lacks successful build, source postflight or uploads')
    origin = artifact['workflow_run']
    require(artifact['id'] == provenance['artifactID'] and artifact['name'] == f'derived-engine-framework-{run_id}-{attempt}' and
            artifact['expired'] is False and artifact['digest'] == 'sha256:' + provenance['artifactSHA256'] and
            origin['id'] == run_id and origin['head_sha'] == source and origin['repository_id'] == repository_id and
            origin['head_repository_id'] == repository_id, 'GitHub artifact identity differs from the approved engine package')
    size = artifact['size_in_bytes']
    require(type(size) is int and 0 < size <= ZIP_LIMIT, 'Approved GitHub ZIP exceeds the diagnostic download bound')
    return {'runID': run_id, 'attempt': attempt, 'engineSourceCommit': source, 'jobID': job['id'], 'workflowID': run['workflow_id'],
            'jobLabels': job['labels'], 'artifactID': artifact['id'], 'artifactName': artifact['name'], 'zipBytes': size,
            'zipSHA256': provenance['artifactSHA256'], 'producerCheckoutVerification': True}


def download_zip(opener, location, destination, identity):
    count = 0
    checksum = hashlib.sha256()
    deadline = time.monotonic() + 150
    # The signed location is separate from the API request. It receives no API credentials.
    with opener.open(urllib.request.Request(location), timeout=20) as response, destination.open('xb') as output:
        while block := response.read(min(1024 * 1024, identity['zipBytes'] - count + 1)):
            count += len(block)
            require(count <= identity['zipBytes'] and time.monotonic() <= deadline, 'Artifact download exceeded its reviewed size or deadline')
            output.write(block)
            checksum.update(block)
    require(count == identity['zipBytes'] and checksum.hexdigest() == identity['zipSHA256'],
            'Original GitHub ZIP differs from the reviewed bytes')


def extract_zip(archive_path, bundle, pins):
    with zipfile.ZipFile(archive_path) as archive:
        entries = archive.infolist()
        names = {entry.filename for entry in entries if not entry.is_dir()}
        prefix = '' if names == set(pins) else BUNDLE_DIRECTORY + '/'
        expected = {prefix + name for name in pins}
        directories = {str(Path(name).parent) + '/' for name in expected if '/' in name}
        if prefix:
            directories.add(prefix)
        require(names == expected and len(entries) <= len(expected) + len(directories) and
                len({entry.filename for entry in entries}) == len(entries), 'ZIP paths are missing, duplicated or outside the approved file set')
        for entry in entries:
            mode = stat.S_IFMT(entry.external_attr >> 16) if entry.create_system == 3 else 0
            if entry.is_dir():
                require(entry.filename in directories and entry.file_size == 0 and mode in (0, stat.S_IFDIR), 'Unexpected ZIP directory')
            else:
                name = entry.filename[len(prefix):]
                require(mode in (0, stat.S_IFREG) and entry.flag_bits & 1 == 0 and entry.file_size == pins[name]['bytes'],
                        'ZIP member is not the approved regular file: ' + name)
        bundle.mkdir(mode=0o700)
        for name, pin in pins.items():
            path = bundle / name
            path.parent.mkdir(parents=True, exist_ok=True)
            checksum = hashlib.sha256()
            count = 0
            with archive.open(prefix + name) as source, path.open('xb') as output:
                while block := source.read(min(1024 * 1024, pin['bytes'] - count + 1)):
                    count += len(block)
                    require(count <= pin['bytes'], 'ZIP member exceeded approved size: ' + name)
                    checksum.update(block)
                    output.write(block)
            require(count == pin['bytes'] and checksum.hexdigest() == pin['sha256'], 'ZIP member differs from approved bytes: ' + name)


def fetch(work, evidence, tools, approved_sha, token, recipe):
    proof = {'status': 'reading-approval', 'approvalSHA256': approved_sha, 'toolchain': tools, 'diagnostic': recipe.name}
    try:
        raw = bounded_approval(os.environ.get('ALCOVE_QUICK_APPROVAL_B64', ''), approved_sha)
        work.mkdir(mode=0o700)
        manifest = work / 'approval.json'
        manifest.write_bytes(raw)
        verifier = module(REPO / 'scripts/verify-derived-chromium-inputs.py')
        approval = verifier.read_approval(manifest, approved_sha)
        provenance = approval['provenance']
        (evidence / 'approved-manifest.json').write_bytes(raw)
        proof['status'] = 'checking-producer'
        proof['provenance'] = provenance
        repo = os.environ['GITHUB_REPOSITORY']
        require(re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', repo) is not None and
                all(part not in ('.', '..') for part in repo.split('/')), 'Unexpected repository identity')
        repository_id = int(os.environ['GITHUB_REPOSITORY_ID'])
        require(bool(token), 'Missing Actions read token for artifact retrieval')
        opener = urllib.request.build_opener(NoRedirect())
        endpoint = f'/repos/{repo}/actions'
        attempt = f'{endpoint}/runs/{provenance["runID"]}/attempts/{provenance["runAttempt"]}'
        artifact_path = f'{endpoint}/artifacts/{provenance["artifactID"]}'
        identity = checked_origin(provenance, repository_id, api_json(opener, attempt, token),
            api_json(opener, attempt + '/jobs?per_page=100', token), api_json(opener, artifact_path, token))
        proof['github'] = identity
        proof['status'] = 'authenticating-original-zip'
        archive = work / 'artifact.zip'
        download_zip(opener, artifact_location(opener, artifact_path, token), archive, identity)
        proof['status'] = 'verifying-approved-files'
        extract_zip(archive, work / 'engine', approval['files'])
        proof['status'] = 'authenticated'
    except urllib.error.URLError as error:
        # A download error can contain the signed URL. Retain only its class and HTTP code.
        proof['failure'] = type(error).__name__
        if isinstance(error, urllib.error.HTTPError):
            proof['httpStatus'] = error.code
        raise ValueError('Artifact service refused the current stage') from None
    finally:
        write_json(evidence / 'fetch.json', proof)


def retained_file(source, target, maximum):
    if not source.is_file() or source.is_symlink():
        return
    with source.open('rb') as original, target.open('xb') as summary:
        count = source.stat().st_size
        if count <= maximum:
            summary.write(original.read(maximum))
        else:
            head = maximum // 2 - 16
            summary.write(original.read(head))
            summary.write(b'\n[bounded log] \n')
            original.seek(-head, os.SEEK_END)
            summary.write(original.read(head))


def retain_motion_capture(source, target):
    maximum = 48 * 1024 * 1024
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    with os.fdopen(os.open(source, flags), 'rb') as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= maximum, 'Invalid raw sidebar capture archive')
        raw = stream.read(maximum + 1)
        require(len(raw) == info.st_size, 'Raw sidebar capture archive changed during retention')
    with target.open('xb') as output:
        output.write(raw)
    return {'bytes': len(raw), 'sha256': hashlib.sha256(raw).hexdigest()}


def run(work, evidence, tools, approved_sha, recipe):
    proof = {'status': 'checking-fetch', 'approvalSHA256': approved_sha, 'toolchain': tools,
             'ordinaryAppLaunched': False, 'productQualified': False, 'diagnostic': recipe.name}
    build = work / 'build'
    runtime = work / 'runtime'
    environment = diagnostic_environment()
    try:
        receipt = json.loads((evidence / 'fetch.json').read_bytes())
        manifest = work / 'approval.json'
        require(receipt['status'] == 'authenticated' and receipt['diagnostic'] == recipe.name and
                approved_sha == receipt['approvalSHA256'] == digest(manifest),
                'Approved engine inputs have no successful fetch receipt')
        require(digest(work / 'artifact.zip') == receipt['github']['zipSHA256'], 'Original ZIP changed between phases')
        source = subprocess.check_output(['/usr/bin/git', 'rev-parse', 'HEAD'], cwd=REPO, text=True, timeout=15).strip()
        require(source == os.environ['GITHUB_SHA'], 'App checkout differs from the dispatched source')
        proof['appSourceCommit'] = source
        sdk = subprocess.check_output(['/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path'],
                                       env=environment, text=True, timeout=20).strip()
        proof['status'] = f'compiling-{recipe.name}-diagnostic'
        command = prepare_command(recipe, source, work / 'engine', manifest, approved_sha, sdk, build)
        with (work / 'compile-driver.log').open('xb') as log:
            compiled = subprocess.run(command, env=environment, stdout=log, stderr=subprocess.STDOUT, timeout=660)
        proof['compileExit'] = compiled.returncode
        require(compiled.returncode == 0, f'{recipe.name} diagnostic refused to compile or package')
        package = build / 'package' / 'receipt.json'
        proof['packageReceiptSHA256'] = digest(package)
        proof['status'] = f'running-{recipe.name}-diagnostic'
        command = runtime_command(recipe, package, proof['packageReceiptSHA256'], runtime)
        with (work / 'runtime-driver.log').open('xb') as log:
            executed = subprocess.run(command, env=environment, stdout=log, stderr=subprocess.STDOUT, timeout=recipe.runtime_timeout)
        proof['runtimeExit'] = executed.returncode
        if recipe.name == 'sidebar-motion':
            archive = runtime / SIDEBAR_MOTION_ARCHIVE
            if archive.exists() or archive.is_symlink():
                proof['rawCapture'] = retain_motion_capture(archive, evidence / SIDEBAR_MOTION_ARCHIVE)
            if executed.returncode in (0, 1):
                with (runtime / 'native-diagnostic.json').open('rb') as stream:
                    raw = stream.read(160001)
                require(0 < len(raw) <= 160000, 'Incomplete runtime motion summary')
                native = json.loads(raw)
                status = 'measured-pass' if executed.returncode == 0 else 'measured-red'
                require(native['status'] == status and proof.get('rawCapture') ==
                        {key: native['archive'][key] for key in ('bytes', 'sha256')},
                        'Measured motion diagnostic requires the exact retained raw archive')
                proof['nativeMotionVerdict'] = status
        require(executed.returncode == 0, f'{recipe.name} diagnostic did not pass its scoped runtime criteria')
        proof['status'] = 'diagnostic-passed'
    finally:
        for name, path, limit in (
            ('compile-driver.log', work / 'compile-driver.log', 512000),
            ('compile-0.log', build / 'compile-0.log', 512000), ('compile-1.log', build / 'compile-1.log', 512000),
            (f'{recipe.name}-package-receipt.json', build / 'package/receipt.json', 5 * 1024 * 1024),
            ('runtime-driver.log', work / 'runtime-driver.log', 512000),
        ):
            retained_file(path, evidence / name, limit)
        for name in recipe.evidence_files:
            retained_file(runtime / name, evidence / name, 160000)
        write_json(evidence / 'diagnostic-driver.json', proof)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('step', choices=('fetch', 'run'))
    args = parser.parse_args()
    token = os.environ.pop('ALCOVE_QUICK_ARTIFACT_TOKEN', '')
    try:
        require(os.environ.get('GITHUB_EVENT_NAME') == 'workflow_dispatch' and os.environ.get('GITHUB_API_URL') == API,
                'Requires the manual public GitHub hosted diagnostic lane')
        recipe = select_recipe(os.environ.get('ALCOVE_DERIVED_DIAGNOSTIC_SUITE', ''))
        tools = module(HERE / 'run-quick-fixture.py').runner_tools()
        temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
        work = temp / 'alcove-hosted-quick-work'
        evidence = temp / 'alcove-hosted-quick-evidence'
        require(evidence.is_dir() and not evidence.is_symlink(), 'Diagnostic evidence directory was not prepared')
        approved_sha = os.environ.get('ALCOVE_QUICK_APPROVAL_SHA256', '')
        require(re.fullmatch(r'[0-9a-f]{64}', approved_sha) is not None, 'Missing separately reviewed approval SHA-256')
        if args.step == 'fetch':
            require(recipe.preparer.is_file() and recipe.runner.is_file() and recipe.loopback.is_file() and
                    digest(recipe.loopback) == recipe.loopback_sha, 'The selected diagnostic recipe is missing or its loopback pin differs')
            if recipe.name in ('core-smoke', 'sidebar-motion'):
                preparer = module(recipe.preparer)
                configured = preparer.SMOKE_RECIPE if recipe.name == 'core-smoke' else preparer.MOTION_RECIPE
                require(all((REPO / name).is_file() for name in (*configured.swift, *configured.support)),
                        'The fixed diagnostic compilation or runtime inputs are missing')
            fetch(work, evidence, tools, approved_sha, token, recipe)
        else:
            run(work, evidence, tools, approved_sha, recipe)
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, subprocess.SubprocessError) as error:
        print('Hosted diagnostic refused or failed: ' + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
