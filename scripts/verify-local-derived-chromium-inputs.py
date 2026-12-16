#!/usr/bin/env python3
"""Verify an explicitly approved local compiler bundle without running engine code."""

import argparse
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tarfile


spec = spec_from_file_location('alcove_local_intake_common', Path(__file__).with_name('verify-derived-chromium-inputs.py'))
VERIFIER = module_from_spec(spec)
spec.loader.exec_module(VERIFIER)
DRIVER = VERIFIER.load_repo_script('build-local-derived-engine.py')
SOURCE, HOSTED = VERIFIER.SOURCE, VERIFIER.HOSTED
require = SOURCE.require
PROVENANCE = DRIVER.PROVENANCE
LOCAL_FILES = {f'local-provenance/{name}.json': 2 * 1024 * 1024 for name in ('prepared', 'compiled', 'binding')}
FILE_LIMITS = VERIFIER.FILE_LIMITS | LOCAL_FILES
SOURCE_ARCHIVE = 'source/derived-ardia-source.tar.gz'
CLANG = 'third_party/llvm-build/Release+Asserts/bin/clang'
RELEASE_FLAGS = {
    'is_official_build': 'true', 'chrome_pgo_phase': '2', 'target_cpu': '"arm64"', 'target_os': '"mac"',
    'is_chrome_branded': 'false', 'use_thin_lto': 'true', 'use_siso': 'true', 'use_remoteexec': 'false',
}


def check_approval(approval):
    require(set(approval) == {'schemaVersion', 'provenance', 'image', 'files'}
            and type(approval['schemaVersion']) is int and approval['schemaVersion'] == 1,
            'Invalid local approval schema')
    provenance = approval['provenance']
    require(isinstance(provenance, dict) and set(provenance) == {'kind', 'sourceCommit', 'derivedCommit', 'engineKey'}
            and provenance['kind'] == PROVENANCE['kind']
            and all(SOURCE.hex_digest(provenance[name], 40) for name in ('sourceCommit', 'derivedCommit', 'engineKey')),
            'Invalid local compiler provenance')
    files = approval['files']
    require(isinstance(files, dict) and set(files) == set(FILE_LIMITS), 'Unexpected local derived input paths')
    for name, maximum in FILE_LIMITS.items():
        VERIFIER.check_pin(files[name], maximum, name)
    VERIFIER.check_pin(approval['image'], 400 * 1024 * 1024, 'framework native image')
    return approval


def read_approval(path, expected_sha256):
    raw = SOURCE.read_bounded(path.parent, path.name, 64_000)
    require(SOURCE.hex_digest(expected_sha256, 64) and SOURCE.digest(raw) == expected_sha256,
            'Local approval SHA-256 differs from the separately supplied digest')
    return check_approval(SOURCE.object_from_json(raw))


def file_pin(bundle, name, maximum):
    value = hashlib.sha256()
    count = 0
    with SOURCE.open_regular(bundle, name) as stream:
        while block := stream.read(min(1024 * 1024, maximum - count + 1)):
            count += len(block)
            require(count <= maximum, 'Local derived input exceeds its bound: ' + name)
            value.update(block)
    return {'bytes': count, 'sha256': value.hexdigest()}


def propose_approval(bundle):
    files = {name: file_pin(bundle, name, maximum) for name, maximum in FILE_LIMITS.items()}
    raw = SOURCE.read_bounded(bundle, VERIFIER.PUBLISHER_RECEIPT, FILE_LIMITS[VERIFIER.PUBLISHER_RECEIPT])
    require(SOURCE.digest(raw) == files[VERIFIER.PUBLISHER_RECEIPT]['sha256'],
            'Local publisher receipt changed while reading the bundle')
    receipt = SOURCE.object_from_json(raw)
    return check_approval({
        'schemaVersion': 1,
        'provenance': {'kind': PROVENANCE['kind'], 'sourceCommit': receipt['producer']['commit'],
                       'derivedCommit': receipt['derivedSource']['commit'], 'engineKey': receipt['derivedSource']['engineKey']},
        'image': {name: receipt['image'][name] for name in ('bytes', 'sha256')},
        'files': files,
    })


def verify_producer_git(producer, expected_commit):
    require(isinstance(producer, dict) and producer.get('commit') == expected_commit,
            'Local producer Git commit differs from approval')
    hashes = producer['filesSHA256']
    require(isinstance(hashes, dict) and set(hashes) == set(DRIVER.PRODUCER_FILES),
            'Local producer Git input inventory differs')
    environment = dict(os.environ, LC_ALL='C', GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_TERMINAL_PROMPT='0')

    def git(*argv):
        return subprocess.check_output((HOSTED.GIT, '--no-replace-objects', *argv),
                                       cwd=VERIFIER.REPO, env=environment, timeout=15,
                                       stderr=subprocess.DEVNULL)

    try:
        require(git('rev-parse', '--verify', expected_commit + '^{commit}').decode().strip() == expected_commit,
                'Local producer Git commit is unavailable')
        for name, expected in hashes.items():
            ref = f'{expected_commit}:{name}'
            require(SOURCE.hex_digest(expected, 64) and 0 < int(git('cat-file', '-s', ref)) <= 2 * 1024 * 1024
                    and SOURCE.digest(git('cat-file', 'blob', ref)) == expected,
                    'Local producer Git input bytes differ: ' + name)
    except (OSError, subprocess.SubprocessError) as error:
        raise ValueError('Could not verify the approved local producer Git inputs') from error


def check_toolchain(records, toolchain):
    require(isinstance(toolchain, dict), 'Local toolchain identity is invalid')
    expected_xcode = toolchain['xcode']
    profile = DRIVER.READINESS.XCODE_PROFILES.get(expected_xcode)
    require(profile is not None and DRIVER.READINESS.macos_26_at_least(toolchain['macOS'], profile[1])
            and all(Path(toolchain[name]).is_absolute() for name in ('developer', 'sdkPath', 'workspace')),
            'Local toolchain identity is invalid')
    sdk_base = Path(toolchain['developer']) / 'Platforms/MacOSX.platform/Developer/SDKs'
    require(Path(toolchain['sdkPath']).is_relative_to(sdk_base), 'Local toolchain SDK is outside the selected Xcode')
    expected_sdk = profile[0]
    expected_canonical = 'macosx' + expected_sdk
    tools = toolchain['tools']
    require(isinstance(tools, dict) and set(tools) == {'xcodebuild','sdkSettings','clang','ld','python','metal','metallib'}
            and all(isinstance(tool, dict) and Path(tool['path']).is_absolute() and SOURCE.hex_digest(tool['sha256'], 64)
                    for tool in tools.values()), 'Local toolchain hashes or paths are invalid')
    for record in records:
        runtime = record['runtime']
        require(isinstance(runtime, dict) and record['toolchain'] == toolchain
                and record['workspace'] == toolchain['workspace']
                and runtime['system'] == 'Darwin' and runtime['architecture'] == 'arm64'
                and runtime['fullXcodeBundlePresent'] is True and runtime['nativeExecution'] is False
                and runtime['status'] == 'ready-for-owned-metal-compile-and-link' and runtime['reasons'] == []
                and runtime['requestedDeveloperDirectory'] == toolchain['developer'], 'Local toolchain receipt differs')
        expected = {'selectedXcode': expected_xcode, 'selectedSDK': expected_sdk, 'selectedSDKPath': toolchain['sdkPath'],
                    'macOS': toolchain['macOS']}
        # Earlier 26.5 receipts recorded the SDK version/path and settings hash.
        canonical = runtime.get('selectedSDKCanonicalName', 'macosx26.5' if expected_sdk == '26.5' else None)
        require(all(runtime[name]['exit'] == 0 and runtime[name]['stdout'] == value for name, value in expected.items())
                and canonical == expected_canonical
                and all(runtime[name]['exit'] == 0 and Path(runtime[name]['stdout']).is_absolute()
                        for name in ('metal','metallib')), 'Local toolchain version or executable probe differs')
    return expected_sdk, tools['sdkSettings']['sha256']


def completed_stage(record, name):
    steps = [step for step in record['steps'] if step['stage'] == name]
    require(len(steps) == 1 and type(steps[0]['exit']) is int and steps[0]['exit'] == 0,
            'Local compile or archive stage did not complete: ' + name)
    return steps[0]


def check_prepared(snapshot, prepared, inputs, approval):
    source = inputs['source']
    files = approval['files']
    matches = {'dependency-revisions.json':'dependencyRevisionsSHA256',
               'cipd-installed.json':'cipdInventorySHA256', 'args.gn':'outArgsSHA256'}
    require(all(source[field] == files[name]['sha256'] for name, field in matches.items())
            and source['otherPinnedInputsSHA256'] == {
                HOSTED.SOURCE_ARCHIVE: files['source/' + HOSTED.SOURCE_ARCHIVE]['sha256'],
                **{row[4]: row[5] for row in HOSTED.HELIUM},
            }, 'Local prepared dependency, GN or Helium input hashes differ')
    closure = {'ardia': HOSTED.ARDIA_COMMIT, 'chromium': HOSTED.CHROMIUM_COMMIT, 'depot-tools': HOSTED.DEPOT_COMMIT,
               **{row[0]: row[3] for row in HOSTED.HELIUM}}
    require(all(prepared['checkouts'][name]['commit'] == commit for name, commit in closure.items())
            and prepared['checkouts']['depot-tools']['tree'] == HOSTED.DEPOT_TREE
            and prepared['sync']['chromiumDEPS'] == HOSTED.DEPS_SHA
            and prepared['sync']['selectedArdiaSiso'] == HOSTED.SISO_INSTANCE,
            'Local source or dependency checkout pins differ')
    dependencies = SOURCE.object_from_json((snapshot/'dependency-revisions.json').read_bytes())
    require(dependencies['src'] == {'url': HOSTED.CHROMIUM_URL, 'rev': HOSTED.CHROMIUM_COMMIT},
            'Local Chromium dependency inventory differs')
    cipd = SOURCE.object_from_json((snapshot/'cipd-installed.json').read_bytes())
    try:
        actual_siso = HOSTED.siso_installation(cipd)
    except HOSTED.BuildError as error:
        raise ValueError(str(error)) from error
    tools = prepared['installedBuildTools']
    require(tools['siso'] == actual_siso and tools['clangSHA256'] == source['installedToolSHA256'][CLANG]
            and all(SOURCE.hex_digest(source['installedToolSHA256'][name],64) for name in (CLANG,DRIVER.SISO)),
            'Local installed compiler or Siso receipt differs')
    expected_pgo = {'bytes': HOSTED.PGO_DECODED_BYTES, 'sha256': HOSTED.PGO_DECODED_SHA256}
    pgo = prepared['armPGO']
    require(pgo['filename'] == HOSTED.PGO and pgo['marker'] == {'expected': HOSTED.PGO,'observed': HOSTED.PGO}
            and pgo['decodedCompilerInput'] == {'expected': expected_pgo, 'observed': expected_pgo},
            'Local decoded ARM PGO compiler input differs')
    arguments = prepared['effectiveGNArguments']
    require(set(arguments) == set(RELEASE_FLAGS) and all(
        re.search(rf'^\s*{name}\s*=\s*{re.escape(value)}\s*$', arguments[name], re.M)
        for name, value in RELEASE_FLAGS.items()), 'Local release GN arguments differ')
    require(prepared['xcodeSelection'] == {'hermeticToolchainSelector':'0',
                                          'systemDeveloperDirectory':inputs['toolchain']['developer']}
            and SOURCE.hex_digest(prepared['sisoEnvironmentSHA256'], 64), 'Local GN toolchain selection differs')
    metal = prepared['metalPreflight']
    require(SOURCE.hex_digest(metal['receiptSHA256'], 64), 'Invalid local Metal preflight receipt hash')
    VERIFIER.check_pin(metal['probe'], 1 << 20, 'recorded local Metal probe')


def check_receipt(snapshot, approval):
    lock = VERIFIER.checked_source_lock(snapshot, approval)
    files = approval['files']
    def read(name):
        return SOURCE.object_from_json((snapshot / name).read_bytes())

    prepared, compiled, binding = (read(f'local-provenance/{name}.json') for name in ('prepared','compiled','binding'))
    publisher = read(VERIFIER.PUBLISHER_RECEIPT)
    records = (prepared, compiled, publisher)
    require(tuple((record['phase'], record['status']) for record in records) in (
        (('prepare','prepared'),('build','compiled'),('package','linked-and-packaged')),
        (('prepare','prepared'),('resume','compiled'),('package','linked-and-packaged')),
    ) and all(type(record['schema']) is int and record['schema'] == 1 and record['provenance'] == PROVENANCE
              and 'source' not in record for record in records), 'Invalid local compiler phase or provenance')
    producer = publisher['producer']
    inputs = publisher['inputs']
    derived = publisher['derivedSource']
    ar = {key:derived[key] for key in ('commit','tree')}
    require(SOURCE.hex_digest(ar['tree'], 40) and inputs['source']['ardia'] == ar
            and all(record['derivedSource'] == derived and record['producer'] == producer for record in records)
            and inputs['producer'] == producer and compiled['inputs'] == inputs, 'Local compiler source bindings differ')
    verify_producer_git(producer, approval['provenance']['sourceCommit'])
    require(producer['filesSHA256']['engine/alcove/source-lock.json'] == files[VERIFIER.SOURCE_LOCK]['sha256']
            and all(producer['filesSHA256']['engine/alcove/patches/' + name] == files['source/' + name]['sha256']
                    for name in HOSTED.PATCHES), 'Local producer Git source pins differ from the bundle')
    sdk_version, sdk_hash = check_toolchain(records, inputs['toolchain'])
    check_prepared(snapshot, prepared, inputs, approval)
    linked = binding['linkedOutput']
    require(isinstance(linked, dict) and set(linked) == {'sha256','entries'}
            and SOURCE.hex_digest(linked['sha256'], 64) and type(linked['entries']) is int and linked['entries'] > 0,
            'Invalid local linked output seal')
    expected = {'preparedReceiptSHA256':files['local-provenance/prepared.json']['sha256'],
                'compiledReceiptSHA256':files['local-provenance/compiled.json']['sha256'],
                'linkedOutput':linked,'ardia':ar}
    require(publisher['localBuildBinding'] == expected
            and all(record['preparedReceiptSHA256'] == expected['preparedReceiptSHA256'] for record in (compiled, publisher))
            and binding == expected | {'provenance': PROVENANCE,'sourceArchiveSHA256':files[SOURCE_ARCHIVE]['sha256']},
            'Local package receipt hashes disagree')
    stage = completed_stage(compiled, '05-build-framework')
    session = stage['ownedCompilerSession']
    require(isinstance(session, dict) and session['quiescent'] is True and session['emptyObservations'] == 2
            and type(session['sessionID']) is int and session['sessionID'] > 1
            and stage['logDrained'] is True and compiled['buildWorkerPolicy']['sisoDependenciesPresent'] is True,
            'Local compiler session did not reach verified quiescence')
    require(stage['command'] == [str(Path(compiled['workspace'])/'ardia/scripts/agent/engine-build'),
                                 '--wait','10','chrome_framework'], 'Unexpected local compile command')
    packaging = completed_stage(publisher, 'package-derived-framework')
    if 'packageProducer' in publisher or 'previousPackageReceiptSHA256' in publisher:
        packager = publisher.get('packageProducer')
        require(isinstance(packager, dict) and SOURCE.hex_digest(packager.get('commit'), 40)
                and SOURCE.hex_digest(publisher.get('previousPackageReceiptSHA256'), 64)
                and packaging.get('command', [])[:1] == ['/usr/bin/tar']
                and '--no-mac-metadata' in packaging['command'],
                'Incomplete local packaging retry evidence')
        verify_producer_git(packager, packager['commit'])
        require(DRIVER.compatible_package_retry(producer, packager),
                'Local packaging retry changed engine inputs')
    require(completed_stage(publisher, 'archive-derived-ardia-source')['command'][-1] == ar['commit'],
            'Local corresponding source archive command differs from the exact derived commit')
    VERIFIER.check_published_inputs(publisher | {'checkouts':prepared['checkouts']}, approval, lock)
    return {'localCompiler': {'kind':PROVENANCE['kind'], 'xcode':inputs['toolchain']['xcode'],
                              'sdkVersion':sdk_version, 'sdkSettingsSHA256':sdk_hash,
                              'compiledReceiptSHA256':expected['compiledReceiptSHA256'],
                              'preparedReceiptSHA256':expected['preparedReceiptSHA256']}}


def verified_inputs(bundle, approval, inspect_macho):
    return VERIFIER._verified_inputs(bundle, check_approval(approval), inspect_macho, check_receipt)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--derived-inputs', type=Path, required=True)
    parser.add_argument('--approval-manifest', type=Path, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--write-local-approval', action='store_true')
    mode.add_argument('--approval-sha256')
    parser.add_argument('--inspect-macho', action='store_true')
    args = parser.parse_args()
    try:
        bundle = args.derived_inputs.absolute()
        manifest = args.approval_manifest.absolute()
        approved = propose_approval(bundle) if args.write_local_approval else read_approval(manifest,args.approval_sha256)
        with verified_inputs(bundle, approved, args.inspect_macho) as verified:
            report = verified.report
        if args.write_local_approval:
            raw = (json.dumps(approved, indent=2, sort_keys=True) + '\n').encode()
            with manifest.open('xb') as stream:
                stream.write(raw)
            report['approvalSHA256'] = SOURCE.digest(raw)
    except (OSError, ValueError, TypeError, KeyError, IndexError, tarfile.TarError,
            plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f'Local derived Chromium input verification failed: {error}', file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
