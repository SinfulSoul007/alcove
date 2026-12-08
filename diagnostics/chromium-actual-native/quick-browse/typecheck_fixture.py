#!/usr/bin/env python3
"""Typecheck the diagnostic entry with the pinned public header and exact Git sources."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import platform
import subprocess
import sys


HERE = Path(__file__).resolve().parent
ARDIA_HEADER_SHA = '230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d'
GUARD_SHA = 'ce979f58f51248865f326adbefe7e00d5d905d20d6a500213da8b9536f1e94e0'


def typecheck(options):
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise ValueError('Require macOS ARM64 for SDK typecheck')
    spec = importlib.util.spec_from_file_location('quick_fixture_build', HERE / 'prepare-quick-fixture.py')
    quick = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(quick)
    repo = options.repo.resolve(strict=True)
    packager = quick.load_packager(repo)
    sdk = options.sdk.resolve(strict=True)
    settings = packager.SOURCE.read_bounded(sdk, 'SDKSettings.json', 64000)
    quick.require(packager.SOURCE.object_from_json(settings).get('CanonicalName') == 'macosx26.5', 'Require macOS SDK 26.5')
    header_path = options.ardia_header.resolve(strict=True)
    public_header = packager.SOURCE.read_bounded(header_path.parent, header_path.name, 512000)
    quick.require(hashlib.sha256(public_header).hexdigest() == ARDIA_HEADER_SHA, 'Ardia public header differs from the reviewed input')
    output = options.output.parent.resolve(strict=True) / options.output.name
    output.mkdir(mode=0o700, exist_ok=False)
    source = output / 'source'
    frozen = packager.freeze_app_source(options.app_source_commit, source)
    entry = quick.stage_fixture(source, output, options.fixture_sha256)
    location = entry.with_name('QuickFixtureLaunchLocation.swift')
    capture_runtime = entry.parent / 'CaptureRuntime.swift'
    guard_reference = options.app_source_commit + ':diagnostics/sidebar-display-clock/CaptureRuntime.swift'
    capture_runtime.write_bytes(subprocess.check_output(['/usr/bin/git', '--no-replace-objects', 'show', guard_reference],
        cwd=repo, env=quick.GIT_ENV, timeout=20))
    quick.require(quick.digest(capture_runtime) == GUARD_SHA, 'CaptureRuntime differs from the reviewed guard')
    module = output / 'ArdiaCore'
    module.mkdir()
    (module / 'ArdiaCore.h').write_bytes(public_header)
    (module / 'module.modulemap').write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    inputs = {path.relative_to(source).as_posix(): quick.digest(path) for path in source.rglob('*') if path.is_file()}
    core = sorted((source / 'Sources/BrowserCore').glob('*.swift'))
    browser = sorted(path for path in (source / 'Sources/Browser').glob('*.swift') if path.name != 'main.swift')
    quick.require(bool(core) and bool(browser), 'Missing Swift compiler source inputs')
    swift = ['/usr/bin/swiftc', '-sdk', str(sdk), '-target', 'arm64-apple-macosx14.0',
             '-module-cache-path', str(output / 'cache'), '-warnings-as-errors']
    commands = [
        [*swift, '-parse-as-library', '-emit-module', '-module-name', 'BrowserCore', *map(str, core),
         '-emit-module-path', str(output / 'BrowserCore.swiftmodule')],
        [*swift, '-typecheck', '-D', 'ALCOVE_DERIVED_ENGINE_IDENTITY', '-I', str(output), '-I', str(module),
         '-I', str(source / 'vendor/ardia-engine-services'), *map(str, browser), str(capture_runtime), str(location), str(entry)],
    ]
    checks = []
    for index, command in enumerate(commands):
        log = output / f'compile-{index}.log'
        with log.open('xb') as stream:
            result = subprocess.run(command, cwd=source, stdout=stream, stderr=subprocess.STDOUT, timeout=180)
        checks.append({'command': command, 'exit': result.returncode, 'logBytes': log.stat().st_size, 'logSHA256': quick.digest(log)})
        if result.returncode:
            break
    quick.require(all(quick.digest(source / path) == value for path, value in inputs.items()), 'Frozen diagnostic sources changed')
    quick.require(quick.digest(entry) == options.fixture_sha256 and quick.digest(capture_runtime) == GUARD_SHA and
                  quick.digest(location) == quick.LAUNCH_LOCATION_SHA and
                  quick.digest(module / 'ArdiaCore.h') == ARDIA_HEADER_SHA, 'Staged compiler support inputs changed')
    receipt = {'sourceCommit': options.app_source_commit, 'sdkVersion': '26.5', 'nativeExecution': False, 'linked': False,
               'ardiaPublicHeaderSHA256': ARDIA_HEADER_SHA, 'captureRuntimeSHA256': GUARD_SHA,
               'launchLocationSHA256': quick.LAUNCH_LOCATION_SHA,
               'fixtureEntrySHA256': options.fixture_sha256, 'ordinaryGitInputs': frozen, 'actualSourceInputs': inputs,
               'recoveryPatchSHA256': quick.RECOVERY_SHA, 'checks': checks}
    receipt_path = output / 'receipt.json'
    receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'compilerExits': [check['exit'] for check in checks], 'receiptSHA256': quick.digest(receipt_path)}))
    return 0 if len(checks) == len(commands) and all(check['exit'] == 0 for check in checks) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ('repo', 'sdk', 'ardia-header', 'output'):
        parser.add_argument('--' + option, required=True, type=Path)
    for option in ('app-source-commit', 'fixture-sha256'):
        parser.add_argument('--' + option, required=True)
    try:
        return typecheck(parser.parse_args())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print('Diagnostic typecheck refused or failed: ' + str(error), file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
