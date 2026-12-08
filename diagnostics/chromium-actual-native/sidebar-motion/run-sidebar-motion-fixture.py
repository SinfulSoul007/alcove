#!/usr/bin/env python3
"""Run the approved Chromium sidebar motion fixture and retain raw owned-window evidence."""
import argparse
from collections import Counter
from importlib.util import module_from_spec, spec_from_file_location
import json
import math
import os
from pathlib import Path
import re
import signal
import struct
import sys
import tempfile
import uuid
import zipfile


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SPEC = spec_from_file_location('owned_diagnostic_supervisor', REPO / 'diagnostics/original-ublock-native/run-ublock-fixture.py')
SUPERVISOR = module_from_spec(SPEC)
SPEC.loader.exec_module(SUPERVISOR)
SOURCE = SUPERVISOR.SOURCE
require = SOURCE.require
RECIPE = SUPERVISOR.RECIPE.MOTION_RECIPE
ERRORS = SUPERVISOR.ERRORS + (zipfile.BadZipFile,)
ARCHIVE = 'sidebar-motion-capture.zip'
CAPTURE_LIMIT = 48 * 1024 * 1024
JSON_FILES = {'motion.json', 'paint-frames.json', 'marker-calibration.json',
              'post-stream-restored.json', 'pinned-reference.json'}
REFERENCE_IMAGES = {'post-stream-restored.png', 'pinned-reference.png'}
FRAME_IMAGE = re.compile(r'[0-9]{3}-(pinned-start|hiding|showing)\.png')
PNG_HEADER = b'\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR'
PHASES = ('pinned-start', 'hiding', 'showing')
PHASE_CRITERIA = (
    'supplies actual owned-window page pixels',
    'paints the owned page through its actual right boundary in every compositor frame',
    'paints the owned page through its fixed bottom inset in every compositor frame',
    'keeps actual right-anchored document pixels aligned with the page boundary',
    'keeps actual bottom-anchored document pixels aligned with the page boundary',
    'settles with both actual document markers at their independently calibrated boundaries',
)
STREAM_CRITERION = 'Owned compositor stream stops without an asynchronous error'
PERMISSION_CRITERION = 'Capture permission remains unchanged without requesting desktop access'
SHARED_CRITERIA = (
    'Uses the actual shown production primary window',
    'Normal sidebar motion is enabled in the disposable process',
    'Begins with a live document and genuinely dirty form',
    *(f'{phase} {check}' for phase in PHASES for check in (
        'reaches the intended native page position', 'retains the original live document and unsaved draft')),
    STREAM_CRITERION, PERMISSION_CRITERION,
    *(f'{phase} {check}' for phase in PHASES for check in PHASE_CRITERIA),
    'Actual compositor pixels show the page expanding after sidebar hide',
    'Actual compositor pixels return to the original pinned page boundary',
    *(f'{phase} includes multiple real intermediate compositor positions' for phase in PHASES[1:]),
)
PRIVATE_CRITERION = 'Private Chromium motion store never requests a saved-data key or creates its metadata root'
WEBKIT_CRITERIA = tuple(check for css in ('#18cd78', '#fafafa', '#151515') for check in (
    f'Actual page paper follows the live {css} document background',
    f'Actual page paper survives AppKit layer redraw for {css}',
))


def archive_capture(capture, archive):
    files, issues = {}, []
    require(capture.is_dir() and not capture.is_symlink(), 'Owned capture directory is unavailable or redirected')
    members = sorted(child.name for child in capture.iterdir()
                     if child.name in JSON_FILES | REFERENCE_IMAGES or FRAME_IMAGE.fullmatch(child.name))
    require(len(members) <= len(JSON_FILES | REFERENCE_IMAGES) + 32, 'Too many owned capture members')
    require(not archive.exists() and not archive.is_symlink(), 'Capture archive already exists')
    total = 0
    temporary = archive.with_suffix('.part')
    try:
        with zipfile.ZipFile(temporary, 'x', compression=zipfile.ZIP_STORED) as zip_file:
            for name in members:
                maximum = 2 * 1024 * 1024 if name.endswith('.png') else 1024 * 1024
                try:
                    data = SOURCE.read_bounded(capture, name, maximum)
                    require(0 < len(data) and total + len(data) < CAPTURE_LIMIT - 8192,
                            'Empty member or capture size budget exceeded')
                except ERRORS as error:
                    issues.append({'file': name, 'error': str(error)})
                    continue
                total += len(data)
                record = {'bytes': len(data), 'sha256': SOURCE.digest(data)}
                if name.endswith('.png') and data.startswith(PNG_HEADER) and len(data) >= 33:
                    record['dimensions'] = list(struct.unpack('>II', data[16:24]))
                files[name] = record
                zip_file.writestr(name, data)
        require(temporary.stat().st_size <= CAPTURE_LIMIT, 'Capture archive size budget exceeded')
        temporary.rename(archive)
    finally:
        temporary.unlink(missing_ok=True)
    return files, issues


def verify_measured_capture(capture, files, native, owner, observed, origin, token):
    require(native['ownedProcessID'] == owner['pid'] and type(native['ownedWindowID']) is int and native['ownedWindowID'] > 0
            and native['contentScope'] == 'currentProcess' and native['permissionsRequested'] is False
            and native['stage'] == 'complete' and native['productQualified'] is False
            and type(native['screenRecordingStateUnchanged']) is bool,
            'Native record does not identify the exact owned window/process and capture scope')
    bootstrap = native['normalStartup']
    normal_window = native['bootstrapNormalWindowID']
    configuration = native['captureConfiguration']
    require(type(normal_window) is int and normal_window > 0 and normal_window != native['ownedWindowID'] and
            native['bootstrapNormalClosed'] is True and type(bootstrap['keyReads']) is int and bootstrap['keyReads'] >= 0 and
            type(bootstrap['metadataRootExists']) is bool and
            re.fullmatch(r'Alcove-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', native['privateProfileDirectory']),
            'Missing distinct, retired normal bootstrap or owned Chromium private-profile namespace')
    require(native['requestedOuterWindowSize'] == [1000, 650] and
            configuration == {'width': 600, 'height': 390, 'minimumFrameInterval': 1 / 60, 'queueDepth': 8,
                              'showsCursor': False, 'pixelFormat': int.from_bytes(b'BGRA', 'big')},
            'Native capture configuration differs from the original marked fixture')
    require(observed['origin'] == origin and observed['token'] == token and observed['overflows'] == 0
            and observed['requests'].count('motion') == 1
            and all(request in ('motion', 'blank') for request in observed['requests']),
            'Owned HTTP record does not match the measured navigation')
    shared, private, legacy = (native[key] for key in ('sharedCriteria', 'privateStoreCriterion', 'legacyWebKitOnly'))
    require(isinstance(shared, list) and tuple(item['id'] for item in shared) == SHARED_CRITERIA
            and isinstance(legacy, list) and tuple(legacy) == WEBKIT_CRITERIA and private['id'] == PRIVATE_CRITERION,
            'Sidebar receipt must separate the exact 33 shared, one measured private-store and six WebKit-only criteria')
    criteria = shared + [private]
    require(all(type(item['passed']) is bool for item in criteria), 'Sidebar criteria must report Boolean verdicts')
    reported = {item['id']: item['passed'] for item in shared}
    require(reported[PERMISSION_CRITERION] == native['screenRecordingStateUnchanged']
            and isinstance(native['streamErrors'], list) and reported[STREAM_CRITERION] == (not native['streamErrors']),
            'Stream error or permission criterion differs from its raw observation')
    require(type(private['keyReads']) is int and private['keyReads'] >= 0
            and type(private['metadataRootExists']) is bool
            and private['passed'] == (private['keyReads'] == 0 and not private['metadataRootExists']),
            'Private-store verdict and key/metadata witnesses differ')
    failures = [item['id'] for item in criteria if not item['passed']]
    require(JSON_FILES | REFERENCE_IMAGES <= files.keys(), 'Sidebar JSON or independent raw reference image is missing')
    integrity = native['captureIntegrity']
    frames = json.loads(SOURCE.read_bounded(capture, 'paint-frames.json', 1024 * 1024),
                        object_pairs_hook=SOURCE.unique_object)
    require(isinstance(frames, list) and len(frames) <= 600 and
            integrity['completeSeen'] == integrity['accepted'] == len(frames) and
            all(integrity[key] == 0 for key in ('invalidComplete', 'overflow', 'retentionFailures')),
            'Complete native samples, omissions and raw frame rows differ')
    clocks = native['events']
    times = [event['hostTime'] for event in clocks]
    require(tuple(event['phase'] for event in clocks) == PHASES
            and [event['targetPinned'] for event in clocks] == [True, False, True]
            and all(math.isfinite(time) for time in times) and times[0] < times[1] < times[2],
            'Missing exact pinned/hide/show phase clock boundaries')
    counts, page_phases, expected_periodic = Counter(), set(), set()
    boundaries = tuple(zip(times, PHASES))
    previous = -math.inf
    for index, frame in enumerate(frames):
        time = frame['presentationTime']
        phase = next((phase for start, phase in reversed(boundaries) if start <= time), 'idle')
        require(math.isfinite(time) and time > previous and frame['phase'] == phase and
                [frame['width'], frame['height']] == [600, 390], 'Raw frame time, phase or dimensions differ')
        if frame['left'] >= 0:
            page_phases.add(phase)
        previous = time
        count = counts[phase]
        if phase != 'idle' and (count < 2 or count % 4 == 0) and len(expected_periodic) < 32:
            expected_periodic.add(f'{index:03d}-{phase}.png')
        counts[phase] += 1
    require(all(reported[f'{phase} {PHASE_CRITERIA[0]}'] == (phase in page_phases) for phase in PHASES),
            'Owned page supply criteria disagree with the complete raw phase population')
    images = native['images']
    require(isinstance(images, list) and len(images) <= 34, 'Malformed native PNG inventory')
    named_images = {item['file']: item for item in images}
    pinned_aligned = None
    for name in REFERENCE_IMAGES:
        record = SOURCE.object_from_json(SOURCE.read_bounded(capture, name.removesuffix('.png') + '.json', 1024 * 1024))
        started, completed = record['captureStarted'], record['captureCompleted']
        require(record['ownedWindowID'] == native['ownedWindowID'] and record['ownedProcessID'] == owner['pid']
                and record['contentScope'] == 'currentProcess' and record['permissionsRequested'] is False
                and record['method'] == 'SCScreenshotManager.desktopIndependentWindow'
                and math.isfinite(started) and math.isfinite(completed) and started <= completed,
                'Raw reference image has a different window or owner')
        require(named_images.get(name) == record, 'Raw reference image has a conflicting receipt')
        if name == 'pinned-reference.png':
            pinned_aligned = record['aligned']
            ruler_readable = record['rulerReadable']
            require(type(pinned_aligned) is bool and type(ruler_readable) is bool
                    and native['pinnedReferenceAligned'] is pinned_aligned
                    and native['pinnedReferenceRulerReadable'] is ruler_readable
                    and (not pinned_aligned or ruler_readable) and completed <= times[0],
                    'Pinned reference alignment or capture boundary is missing')
        else:
            require(started >= max(times[-1], previous), 'Restored reference precedes the transition or stream')
    passed = not failures and pinned_aligned
    require((native['verdict'], owner['exit']) == (('measured-pass', 0) if passed else ('measured-red', 1)),
            'Native exit and verdict disagree with the measured checks and pinned reference')
    require(len(images) == len({item['file'] for item in images}) and
            set(named_images) == {name for name in files if name.endswith('.png')} and
            set(named_images) - REFERENCE_IMAGES == expected_periodic and
            all(SOURCE.hex_digest(item['sha256'], 64) and files[name]['sha256'] == item['sha256'] and
                files[name].get('dimensions') == [600, 390] for name, item in named_images.items()),
            'Raw capture PNGs are missing, malformed or differ from the native receipt')
    for name in expected_periodic:
        frame = frames[int(name[:3])]
        item = named_images[name]
        require(item['presentationTime'] == frame['presentationTime'] and item['phase'] == frame['phase'],
                'Retained PNG phase or PTS differs from its original frame row')
    return failures, pinned_aligned


def run(options, result):
    result['toolchain'] = SUPERVISOR.runner_tools()
    receipt = options.receipt.parent.resolve(strict=True) / options.receipt.name
    executable, build = SUPERVISOR.checked_bundle(receipt, options.receipt_sha256, RECIPE)
    loopback = HERE / 'loopback_sidebar_motion.py'
    loopback_data = SOURCE.read_bounded(HERE, loopback.name, 128 * 1024)
    loopback_sha = SOURCE.digest(loopback_data)
    require(loopback_sha == options.loopback_sha256 == build['fixtureSHA256'][loopback.relative_to(REPO).as_posix()],
            'Owned loopback differs from the Git-bound diagnostic recipe')
    result.update(appSourceCommit=build['appSourceCommit'], loopbackSHA256=loopback_sha)

    runner_temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    allowed = ('PATH', 'HOME', 'TMPDIR', 'USER', 'LOGNAME', 'LANG', 'DEVELOPER_DIR',
               'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT', 'RUNNER_OS')
    environment = {name: os.environ[name] for name in allowed if name in os.environ}
    environment['RUNNER_TEMP'] = str(runner_temp)
    output = options.evidence
    token = uuid.uuid4().hex
    with tempfile.TemporaryDirectory(prefix='alcove-sidebar-motion-', dir=runner_temp) as temporary:
        root = Path(temporary)
        capture = root / 'capture'
        files, issues = {}, []
        owned_loopback = root / loopback.name
        owned_loopback.write_bytes(loopback_data)
        records = root / 'loopback-requests.json'
        server = SUPERVISOR.OwnedProcess([sys.executable, '-I', '-B', str(owned_loopback), '--seconds', '200',
                                          '--token', token, '--records', str(records)], root, environment)
        try:
            origin = SUPERVISOR.origin_from_line(server.first_line(8))
            input_file = root / 'input.json'
            input_file.write_text(json.dumps({'root': root.as_uri(), 'origin': origin, 'token': token}) + '\n')
            owner = SUPERVISOR.OwnedProcess([str(executable)], root, dict(environment, ALCOVE_SIDEBAR_MOTION_INPUT=str(input_file)))
            try:
                result['timedOut'] = not owner.wait(180)
            finally:
                result['owner'] = owner.finish(output, 'owner', signal.SIGTERM)
        finally:
            try:
                result['server'] = server.finish(output, 'loopback', signal.SIGINT)
            finally:
                if capture.exists() or capture.is_symlink():
                    archive = output / ARCHIVE
                    files, issues = archive_capture(capture, archive)
                    result['archive'] = {'file': ARCHIVE, 'bytes': archive.stat().st_size,
                                         'sha256': SUPERVISOR.PREVIEW.digest(archive), 'members': files,
                                         'omitted': issues}
        observed = SUPERVISOR.retain_record(records, output)
        SUPERVISOR.checked_bundle(receipt, options.receipt_sha256, RECIPE)
        result['bundleReverified'] = True
        require(result.get('timedOut') is False and result.get('owner', {}).get('logDrained') is True
                and result.get('server', {}).get('exit') == 0 and result['server']['logDrained'],
                'Owner or loopback lifecycle did not complete')
        native = SOURCE.object_from_json(SOURCE.read_bounded(capture, 'motion.json', 1024 * 1024))
        result['nativeVerdict'] = native['verdict']
        result['nativeStage'] = native['stage']
        require(native['verdict'] in ('measured-pass', 'measured-red') and not issues,
                'The owned capture did not produce a complete measured verdict')
        failures, pinned_aligned = verify_measured_capture(capture, files, native, result['owner'], observed, origin, token)
        result.update(status=native['verdict'], sharedChecks=33, measuredPrivateStoreChecks=1, legacyWebKitOnly=6,
                      failedCriteria=failures, pinnedReferenceAligned=pinned_aligned)
        return 1 if native['verdict'] == 'measured-red' else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--receipt-sha256', required=True)
    parser.add_argument('--loopback-sha256', required=True)
    parser.add_argument('--evidence', required=True, type=Path)
    options = parser.parse_args()

    def interrupted(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    options.evidence = options.evidence.parent.resolve(strict=True) / options.evidence.name
    options.evidence.mkdir(mode=0o700)
    result = {'diagnosticOnly': True, 'productQualified': False, 'status': 'incomplete',
              'buildReceiptSHA256': options.receipt_sha256}
    try:
        return run(options, result)
    except ERRORS + (KeyboardInterrupt,) as error:
        result['failure'] = str(error) or type(error).__name__
        print('Sidebar motion diagnostic incomplete: ' + result['failure'], file=sys.stderr)
        return 2
    finally:
        (options.evidence / 'native-diagnostic.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')


if __name__ == '__main__':
    raise SystemExit(main())
