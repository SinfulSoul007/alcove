#!/usr/bin/env python3
"""Build a source-exact private-window diagnostic and reap its native process."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import runpy
import shutil
import subprocess
import sys

from sidebar_motion_telemetry import summarize_auxiliary

parser = argparse.ArgumentParser(description=__doc__)
mode_group = parser.add_mutually_exclusive_group()
mode_group.add_argument('--paired', action='store_true', help='Use one build for separate control and instrumented captures')
mode_group.add_argument('--inset-pair', action='store_true', help='Use the same macOS 26 build for a control and two inset-motion captures')
mode_group.add_argument('--persistent-pair', action='store_true', help='Compare one ordinary and two pre-paint persistent viewport captures')
args = parser.parse_args()
paired_build = args.paired or args.inset_pair or args.persistent_pair
mac26_diagnostic = args.inset_pair or args.persistent_pair
sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
if paired_build:
    runner = os.environ
    hosted = (runner.get('GITHUB_ACTIONS') == 'true' and runner.get('RUNNER_ENVIRONMENT') == 'github-hosted'
              and platform.system() == 'Darwin' and platform.machine() == 'arm64'
              and platform.mac_ver()[0].split('.')[0] == '26')
    if not hosted:
        raise SystemExit('Paired sidebar capture requires a disposable macOS 26 ARM64 GitHub-hosted runner')
    xcode = subprocess.check_output(['xcodebuild', '-version'], text=True).splitlines()[0]
    selected_version = subprocess.check_output(['xcrun', '--show-sdk-version'], text=True).strip()
    if xcode != 'Xcode 26.5' or selected_version != '26.5':
        raise SystemExit('Paired sidebar capture requires Xcode 26.5 and the selected SDK 26.5')

root = Path('.build/sidebar-motion').resolve()
source = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
tracked = subprocess.check_output(['git', 'ls-files', 'Sources', 'Resources', 'scripts', '.github/workflows/ci.yml'], text=True).splitlines()
helper = 'scripts/SidebarRunLoopTelemetry.swift'
runtime_guard = Path('diagnostics/sidebar-display-clock/CaptureRuntime.swift')
if mac26_diagnostic:
    tracked += subprocess.check_output(['git', 'ls-files', str(runtime_guard)], text=True).splitlines()
if args.persistent_pair:
    paired_modes = ('persistent-control', 'persistent', 'persistent-traced')
    browser_defines = ['-D', 'ALCOVE_SIDEBAR_PERSISTENT_INSETS']
elif args.inset_pair:
    paired_modes = ('original-control', 'inset', 'inset-traced')
    browser_defines = ['-D', 'ALCOVE_SIDEBAR_INSET_MOTION']
else:
    paired_modes = ('original-control', 'control', 'traced')
    browser_defines = []
core_sources = sorted(Path('Sources/BrowserCore').glob('*.swift'))
browser_sources = [path for path in sorted(Path('Sources/Browser').glob('*.swift')) if path.name != 'main.swift']
browser_sources += [Path(helper), Path('scripts/SidebarMotionChecks.swift')]
if mac26_diagnostic:
    browser_sources.append(runtime_guard)
resource_trees = (Path('Resources/WebsiteProtection'), Path('Sources/Browser/ReaderAssets'))

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None

def prepare_output(directory, paired):
    try:
        directory.mkdir(parents=True, exist_ok=not paired)
    except FileExistsError:
        raise SystemExit(f'Paired sidebar capture requires a fresh build root: {directory}') from None

def resource_inputs(trees):
    files = []
    for tree in trees:
        if not tree.is_dir() or tree.is_symlink():
            raise SystemExit(f'Invalid resource directory: {tree}')
        for entry in sorted(tree.rglob('*')):
            if entry.is_symlink() or not (entry.is_file() or entry.is_dir()):
                raise SystemExit(f'Invalid resource input: {entry}')
            if entry.is_file():
                files.append((entry, Path(tree.name) / entry.relative_to(tree)))
    return files

def source_exact_inputs(paths, committed):
    for path in paths:
        if path.is_symlink() or not path.is_file() or str(path) not in committed or sha(path) != committed[str(path)]:
            raise SystemExit(f'Paired compiler or resource input differs from committed source: {path}')

def valid_png(capture, record):
    name, digest = record.get('file'), record.get('sha256')
    if (not isinstance(name, str) or name != Path(name).name or Path(name).suffix != '.png'
            or not isinstance(digest, str) or re.fullmatch(r'[0-9a-fA-F]{64}', digest) is None):
        return False
    path = capture / name
    return not path.is_symlink() and path.is_file() and sha(path) == digest.lower()

def inset_motion_evidence(capture, motion, native_pid, requested):
    path = capture / 'inset-motion.json'
    proof = {'requested': requested, 'sha256': sha(path), 'valid': False}
    if not requested:
        proof['valid'] = not path.exists() and 'insetMotionCompleted' not in motion
        return proof
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024 * 1024:
        return proof
    try:
        evidence = json.loads(path.read_text())
        if (evidence['ownedProcessID'] != native_pid or evidence['ownedWindowID'] != motion.get('ownedWindowID')
                or evidence['handoffsCaptured'] is not True or evidence['inputRestored'] is not True
                or motion.get('insetMotionCompleted') is not True):
            return proof
        phases = evidence['phases']
        if [phase['phase'] for phase in phases] != ['hiding', 'showing']:
            return proof
        for phase in phases:
            started, finished = phase['started'], phase['finished']
            changes, dropped = phase['nativeSizeChanges'], phase['dropped']
            if (any(type(time) not in (int, float) or not math.isfinite(time) for time in (started, finished))
                    or finished <= started or phase['outcome'] != 'settled' or phase.get('settledWindowRect') is None
                    or type(changes) is not int or changes not in range(3) or type(dropped) is not int or dropped != 0
                    or not isinstance(phase['placements'], list) or not 3 <= len(phase['placements']) <= 256):
                return proof
        proof['valid'] = True
    except (OSError, TypeError, ValueError, KeyError):
        pass
    return proof

def source_hashes():
    return {name: sha(Path(name)) for name in tracked}

inputs = source_hashes()
resource_files = []
if paired_build:
    committed = {
        name: hashlib.sha256(subprocess.check_output(['git', 'show', f'{source}:{name}'])).hexdigest()
        for name in tracked
    }
    if committed != inputs:
        raise SystemExit('Paired sidebar capture inputs differ from the dispatched source')
    resource_files = resource_inputs(resource_trees)
    source_exact_inputs([*core_sources, *browser_sources, *(path for path, _ in resource_files),
                         Path('scripts/run-sidebar-motion.py'), Path('scripts/sidebar_motion_telemetry.py'),
                         Path('scripts/sidebar_persistent_viewport.py')], committed)
prepare_output(root, paired_build)
if paired_build:
    pair = root / 'paired'
    pair.mkdir()
    for mode in paired_modes:
        (pair / mode).mkdir()

if args.persistent_pair:
    summarize_persistent_viewport = runpy.run_path('scripts/sidebar_persistent_viewport.py')['summarize']

target_version = '26.0' if mac26_diagnostic else '14.0'
flags = ['-sdk', sdk, '-target', os.uname().machine + '-apple-macosx' + target_version,
         '-module-cache-path', str(root / 'cache'), '-warnings-as-errors', '-O']

def compile(name, args):
    with (root / (name + '-compile.log')).open('wb') as output:
        result = subprocess.run(['xcrun', 'swiftc', *flags, *args], stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        print((root / (name + '-compile.log')).read_text(), flush=True)
        raise SystemExit(result.returncode)

core = root / 'libBrowserCore.dylib'
compile('core', ['-whole-module-optimization', '-emit-module', '-emit-library', '-module-name', 'BrowserCore',
                *map(str, core_sources),
                '-o', str(core), '-emit-module-path', str(root / 'BrowserCore.swiftmodule')])
app = root / 'Alcove Sidebar Motion QA.app'
mac = app / 'Contents/MacOS'
resources = app / 'Contents/Resources'
mac.mkdir(parents=True, exist_ok=True)
resources.mkdir(exist_ok=True)
if paired_build:
    for tree in resource_trees:
        (resources / tree.name).mkdir()
    for source_path, relative in resource_files:
        data = source_path.read_bytes()
        if hashlib.sha256(data).hexdigest() != committed[str(source_path)]:
            raise SystemExit(f'Resource changed during paired staging: {source_path}')
        target = resources / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
else:
    for tree in resource_trees:
        shutil.copytree(tree, resources / tree.name, dirs_exist_ok=True)
info = app / 'Contents/Info.plist'
info.write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'dev.alcove.qa.sidebar-motion', 'CFBundleExecutable': 'SidebarMotion',
    'CFBundleName': 'Alcove Sidebar Motion QA', 'CFBundlePackageType': 'APPL',
    'CFBundleVersion': '1', 'LSMinimumSystemVersion': target_version,
    'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
}))
binary = mac / 'SidebarMotion'
compile('browser', [*browser_defines, '-parse-as-library', '-I', str(root), '-L', str(root), '-lBrowserCore',
                   '-Xlinker', '-rpath', '-Xlinker', str(root),
                   *map(str, browser_sources), '-o', str(binary)])
subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True)

def build_hashes():
    return {'binarySHA256': sha(binary), 'infoSHA256': sha(info), 'coreSHA256': sha(core),
            'resourceSHA256': {str(relative): sha(resources / relative) for _, relative in resource_files}}

frozen_build = build_hashes()

def run_case(directory, settings, paired, ordinary_reference=None):
    capture = directory / 'capture'
    env = {**os.environ, **settings, 'ALCOVE_MOTION_OUTPUT': str(capture)}
    runloop_path = capture / 'runloop-telemetry.json'
    if not paired:
        runloop_path.unlink(missing_ok=True)
    before_inputs, before_build = source_hashes(), build_hashes()
    timed_out = False
    child = None
    code = None
    launch_error = None
    with (directory / 'native.log').open('wb') as output:
        if paired and (before_inputs != inputs or before_build != frozen_build):
            launch_error = 'Frozen source or binary changed before native execution'
        else:
            try:
                child = subprocess.Popen([str(binary)], env=env, stdout=output, stderr=subprocess.STDOUT,
                                         start_new_session=True)
                try:
                    code = child.wait(timeout=90)
                except subprocess.TimeoutExpired:
                    timed_out = True
                    child.terminate()
                    try:
                        code = child.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        code = child.wait(timeout=10)
            except (OSError, subprocess.TimeoutExpired) as error:
                launch_error = str(error)
    log = (directory / 'native.log').read_text(errors='replace')
    print(log, flush=True)
    after_inputs, after_build = source_hashes(), build_hashes()
    unchanged = before_inputs == inputs == after_inputs
    build_unchanged = before_build == frozen_build == after_build
    artifact_error = None
    motion, images = {}, []
    try:
        motion_path = capture / 'motion.json'
        parsed = json.loads(motion_path.read_text()) if motion_path.is_file() else {}
        if not isinstance(parsed, dict):
            raise ValueError('Native motion report must be a JSON object')
        motion = parsed
        images = motion.get('images', [])
        images_good = isinstance(images, list) and bool(images) and all(valid_png(capture, record) for record in images)
    except (OSError, ValueError, AttributeError, KeyError, TypeError) as error:
        artifact_error = str(error)
        images_good = False
    passed = len(re.findall(r'^PASS:', log, re.M))
    failed = re.findall(r'^FAIL:.*$', log, re.M)
    marked = env.get('ALCOVE_MOTION_MARKERS') == '1'
    expected_checks = 40 if marked else 31
    native_pid = child.pid if child is not None else None
    native_reaped = child is not None and child.returncode is not None
    good = (code == 0 and not timed_out and unchanged and not failed and passed == expected_checks
            and motion.get('checks') == expected_checks and motion.get('failures') == 0
            and motion.get('ownedProcessID') == native_pid and motion.get('contentScope') == 'currentProcess'
            and motion.get('permissionsRequested') is False and motion.get('screenRecordingStateUnchanged') is True
            and images_good)
    receipt = {'source': source, 'inputs': inputs, 'inputsUnchanged': unchanged,
               'markedDocument': marked, 'expectedChecks': expected_checks,
               'runLoopTelemetry': {'requested': env.get('ALCOVE_MOTION_RUNLOOP_TRACE') == '1',
                                    'sha256': sha(runloop_path)},
               'nativeExit': code, 'nativeReaped': native_reaped, 'timedOut': timed_out, 'nativePID': native_pid,
               'passes': passed, 'failures': failed, 'images': images, 'good': good,
               'binarySHA256': after_build['binarySHA256'], 'metrics': motion.get('metrics', []), 'sdk': sdk,
               'optimization': '-O', 'coreWholeModuleOptimization': True,
               'scope': motion.get('scope', 'Native experiment did not complete')}
    if paired:
        receipt.update(settings=settings, inputsBefore=before_inputs, inputsAfter=after_inputs,
                       buildBefore=before_build, buildAfter=after_build, buildUnchanged=build_unchanged,
                       oracleGood=good, good=good and build_unchanged, launchError=launch_error,
                       artifactError=artifact_error,
                       auxiliary=summarize_auxiliary(capture, settings, motion))
    if args.inset_pair:
        requested = settings.get('ALCOVE_MOTION_OBSCURED_INSETS') == '1'
        proof = inset_motion_evidence(capture, motion, native_pid, requested)
        receipt.update(insetMotion=proof, good=receipt['good'] and proof['valid'])
    if args.persistent_pair:
        candidate = settings['ALCOVE_MOTION_PERSISTENT_VIEWPORT'] == 'candidate'
        proof = summarize_persistent_viewport(capture, motion, native_pid, candidate, ordinary_reference)
        proof['legacyEvidenceIntact'] = (code in (0, 1) and native_reaped and not timed_out and unchanged and build_unchanged
            and images_good and marked and motion.get('checks') == expected_checks
            and motion.get('failures') == len(failed) and passed + len(failed) == expected_checks
            and code == (1 if failed else 0) and motion.get('ownedProcessID') == native_pid
            and motion.get('contentScope') == 'currentProcess' and motion.get('permissionsRequested') is False
            and motion.get('screenRecordingStateUnchanged') is True)
        receipt['persistentViewport'] = proof
    (directory / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print('SIDEBAR_MOTION_QUALIFICATION', json.dumps({
        key: receipt[key] for key in ['good', 'nativeExit', 'passes', 'failures', 'metrics']
    }), flush=True)
    return receipt

if not paired_build:
    sys.exit(0 if run_case(root, {}, paired=False)['good'] else 1)

cases = {}
ordinary_reference = None
for index, mode in enumerate(paired_modes):
    trace = '1' if index == 2 else '0'
    dom = trace if mac26_diagnostic else ('0' if index == 0 else '1')
    settings = {'ALCOVE_MOTION_PAIRED': '1', 'ALCOVE_MOTION_MARKERS': '1', 'ALCOVE_MOTION_GEOMETRY': 'off',
                'ALCOVE_MOTION_DOCUMENT_GEOMETRY': dom, 'ALCOVE_MOTION_FRAME_SIZE_TRACE': trace,
                'ALCOVE_MOTION_RUNLOOP_TRACE': trace}
    if args.inset_pair:
        settings['ALCOVE_MOTION_OBSCURED_INSETS'] = '1' if index > 0 else '0'
    if args.persistent_pair:
        settings['ALCOVE_MOTION_PERSISTENT_VIEWPORT'] = 'control' if index == 0 else 'candidate'
        settings['ALCOVE_MOTION_PERSISTENT_RIGHT_INSET'] = str(ordinary_reference[0]) if ordinary_reference else ''
        settings['ALCOVE_MOTION_PERSISTENT_BOTTOM_INSET'] = str(ordinary_reference[1]) if ordinary_reference else ''
    cases[mode] = run_case(pair / mode, settings, paired=True, ordinary_reference=ordinary_reference)
    if args.persistent_pair and index == 0:
        proof = cases[mode]['persistentViewport']
        if proof['legacyEvidenceIntact'] and proof['valid'] and proof['stableReferenceGood']:
            ordinary_reference = proof['referenceCSSInsets']
paired_good = all(receipt['good'] for receipt in cases.values())
paired_receipt = {
    'source': source, 'sdk': sdk, 'build': frozen_build, 'good': paired_good,
    'compiledSources': [str(path) for path in [*core_sources, *browser_sources]],
    'copiedResources': {str(relative): str(path) for path, relative in resource_files},
    'cases': {
        mode: {key: receipt[key] for key in ('nativeExit', 'nativeReaped', 'passes', 'failures', 'oracleGood', 'good')}
              | ({'insetMotion': receipt['insetMotion']} if args.inset_pair else {})
              | ({'persistentViewport': receipt['persistentViewport']} if args.persistent_pair else {})
        for mode, receipt in cases.items()
    },
}
if args.inset_pair:
    paired_receipt.update(compilerDefines=browser_defines, deploymentTarget=target_version,
                          insetCasesPassed=all(cases[mode]['good'] for mode in ('inset', 'inset-traced')))
if args.persistent_pair:
    paired_receipt.update(compilerDefines=browser_defines, deploymentTarget=target_version,
        ordinaryStableCalibrationGood=ordinary_reference is not None,
        persistentViewportComparisonGood=ordinary_reference is not None and all(
            cases[mode]['persistentViewport']['legacyEvidenceIntact'] and cases[mode]['persistentViewport']['valid']
            and cases[mode]['persistentViewport']['visibleGood'] for mode in paired_modes[1:]))
(pair / 'receipt.json').write_text(json.dumps(paired_receipt, indent=2) + '\n')
sys.exit(0 if paired_good else 1)
