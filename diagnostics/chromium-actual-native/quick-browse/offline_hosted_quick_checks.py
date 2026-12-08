#!/usr/bin/env python3
"""Exercise both hosted diagnostic recipes without sockets or app execution."""
import base64
from copy import deepcopy
import io
import os
from pathlib import Path
import stat
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import urllib.error
import warnings
import zipfile

import hosted_quick_diagnostic as lane


class HostedQuickChecks(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.pins = {name: {'bytes': len(data), 'sha256': lane.hashlib.sha256(data).hexdigest()}
                     for name, data in self.data.items()}

    data = {'ArdiaCore.h': b'public', 'source/receipt.json': b'fixture'}

    def archive(self, name, entries):
        path = self.root / name
        with zipfile.ZipFile(path, 'w') as output:
            for member, bytes_ in entries:
                output.writestr(member, bytes_)
        return path

    def test_reviewed_approval_bytes(self):
        raw = b'{"schemaVersion":1}\n'
        encoded = base64.b64encode(raw).decode('ascii')
        digest = lane.hashlib.sha256(raw).hexdigest()
        self.assertEqual(lane.bounded_approval(encoded, digest), raw)
        for unapproved, supplied in ((encoded, '0' * 64), (encoded + '!', digest), ('', digest), ('A' * 85337, digest)):
            with self.assertRaises(ValueError):
                lane.bounded_approval(unapproved, supplied)

    def producer(self):
        source = '1' * 40
        sha256 = '2' * 64
        identity = {'runID': 101, 'runAttempt': 2, 'sourceCommit': source, 'artifactID': 401, 'artifactSHA256': sha256}
        run = {'id': 101, 'run_attempt': 2, 'head_sha': source, 'repository': {'id': 4}, 'head_repository': {'id': 4},
               'path': '.github/workflows/ci.yml', 'event': 'workflow_dispatch', 'status': 'completed', 'conclusion': 'success',
               'workflow_id': 9}
        steps = [{'name': name, 'conclusion': 'success'} for name in ('Verify checkout and build the isolated source tree',
                 'Verify exact checkout and tracked bytes after the build', 'Run actions/upload-artifact@approved-action',
                 'Run actions/upload-artifact@approved-action')]
        jobs = {'total_count': 1, 'jobs': [{'id': 201, 'name': 'Derived Chromium source build (full)', 'run_id': 101,
            'run_attempt': 2, 'head_sha': source, 'status': 'completed', 'conclusion': 'success', 'labels': ['macos-26'], 'steps': steps}]}
        artifact = {'id': 401, 'name': 'derived-engine-framework-101-2', 'expired': False, 'digest': 'sha256:' + sha256,
            'size_in_bytes': 17, 'workflow_run': {'id': 101, 'head_sha': source, 'repository_id': 4, 'head_repository_id': 4}}
        return identity, run, jobs, artifact

    def test_run_job_and_artifact_must_match(self):
        identity, run, jobs, artifact = self.producer()
        self.assertEqual(lane.checked_origin(identity, 4, run, jobs, artifact)['zipSHA256'], identity['artifactSHA256'])
        for name, change in (
            ('wrong source', lambda r, j, a: r.update(head_sha='3' * 40)),
            ('wrong attempt', lambda r, j, a: r.update(run_attempt=1)),
            ('foreign repository', lambda r, j, a: r['head_repository'].update(id=20)),
            ('producer failed', lambda r, j, a: j['jobs'][0].update(conclusion='failure')),
            ('postflight failed', lambda r, j, a: j['jobs'][0]['steps'][1].update(conclusion='failure')),
            ('framework not uploaded', lambda r, j, a: j['jobs'][0]['steps'][-1].update(conclusion='skipped')),
            ('failure evidence', lambda r, j, a: a.update(name='engine-source-build-evidence-101-2')),
            ('first attempt artifact', lambda r, j, a: a.update(name='derived-engine-framework-101-1')),
            ('wrong zip digest', lambda r, j, a: a.update(digest='sha256:' + '0' * 64)),
            ('missing artifact attempt run', lambda r, j, a: a['workflow_run'].update(id=999)),
        ):
            with self.subTest(name=name), self.assertRaises(ValueError):
                payload = deepcopy((run, jobs, artifact))
                change(*payload)
                lane.checked_origin(identity, 4, *payload)

    def test_exact_flat_and_rooted_zip(self):
        for index, prefix in enumerate(('', lane.BUNDLE_DIRECTORY + '/')):
            entries = [(prefix + name, data) for name, data in self.data.items()]
            if prefix:
                entries.extend(((prefix, b''), (prefix + 'source/', b'')))
            path = self.archive(f'archive{index}.zip', entries)
            output = self.root / f'extract{index}'
            lane.extract_zip(path, output, self.pins)
            self.assertEqual({p.relative_to(output).as_posix(): p.read_bytes()
                              for p in output.rglob('*') if p.is_file()}, self.data)

    def test_reject_extra_alias_duplicate_symlink_and_changed_bytes(self):
        regular = list(self.data.items())
        link = zipfile.ZipInfo('ArdiaCore.h')
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for index, entries in enumerate((regular + [('../foreign', b'data')], regular + [regular[0]],
            [('./ArdiaCore.h', b'public'), regular[1]], [(link, b'public'), regular[1]],
            [('ArdiaCore.h', b'foobar'), regular[1]], [('ArdiaCore.h', b'reviewed?'), regular[1]])):
            with warnings.catch_warnings():
                warnings.simplefilter('ignore', UserWarning)
                archive = self.archive(f'bad{index}.zip', entries)
            with self.subTest(index=index), self.assertRaises(ValueError):
                lane.extract_zip(archive, self.root / f'refused{index}', self.pins)
            self.assertFalse((self.root / 'foreign').exists())

    def test_api_token_stays_off_signed_download_and_zip_digest_is_checked(self):
        payload = b'original zip fixture'

        class Opener:
            def __init__(self):
                self.requests = []

            def open(self, request, timeout):
                self.requests.append(request)
                if request.full_url.startswith(lane.API + '/'):
                    raise urllib.error.HTTPError(request.full_url, 302, 'Found', {'Location': 'https://file.example.test/opaque?ticket=private'}, io.BytesIO())
                return io.BytesIO(payload)

        opener = Opener()
        url = lane.artifact_location(opener, '/repos/source/browser/actions/artifacts/401', 'api-credential')
        expected = {'zipBytes': len(payload), 'zipSHA256': lane.hashlib.sha256(payload).hexdigest()}
        lane.download_zip(opener, url, self.root / 'archive.zip', expected)
        self.assertEqual(opener.requests[0].get_header('Authorization'), 'Bearer api-credential')
        self.assertIsNone(opener.requests[1].get_header('Authorization'))
        with self.assertRaisesRegex(ValueError, 'Original GitHub ZIP'):
            lane.download_zip(opener, url, self.root / 'bad.zip', dict(expected, zipSHA256='0' * 64))

    def test_runner_qualification_cannot_inherit_the_fetch_token(self):
        (self.root / 'alcove-hosted-quick-evidence').mkdir()
        observed = []
        selected = lane.select_recipe('engine-derived-quick-diagnostic')
        loopback = self.root / 'loopback.py'
        loopback.write_bytes(b'loopback fixture')
        selected = selected._replace(preparer=loopback, runner=loopback, loopback=loopback, loopback_sha=lane.digest(loopback))

        def tools():
            self.assertNotIn('ALCOVE_QUICK_ARTIFACT_TOKEN', os.environ)
            observed.append('qualified')
            return {'xcode': 'fixture'}

        def fetch(_work, _evidence, _tools, _approval, token, recipe):
            self.assertNotIn('ALCOVE_QUICK_ARTIFACT_TOKEN', os.environ)
            self.assertEqual(token, 'test-read-token')
            self.assertEqual(recipe.name, 'quick')
            observed.append('authorized-fetch')

        environment = {'GITHUB_EVENT_NAME': 'workflow_dispatch', 'GITHUB_API_URL': lane.API,
            'RUNNER_TEMP': str(self.root), 'ALCOVE_QUICK_APPROVAL_SHA256': '1' * 64,
            'ALCOVE_DERIVED_DIAGNOSTIC_SUITE': 'engine-derived-quick-diagnostic',
            'ALCOVE_QUICK_ARTIFACT_TOKEN': 'test-read-token'}
        with patch.dict(os.environ, environment, clear=True), patch.object(sys, 'argv', ['lane', 'fetch']), \
                patch.object(lane, 'select_recipe', return_value=selected), \
                patch.object(lane, 'module', return_value=SimpleNamespace(runner_tools=tools)), patch.object(lane, 'fetch', fetch):
            self.assertEqual(lane.main(), 0)
        self.assertEqual(observed, ['qualified', 'authorized-fetch'])

    def test_fixed_recipe_commands_use_their_actual_argument_contracts(self):
        quick = lane.select_recipe('engine-derived-quick-diagnostic')
        ublock = lane.select_recipe('engine-derived-ublock-diagnostic')
        common = ['--app-source-commit', 'app-source', '--derived-inputs', 'engine', '--approval-manifest', 'approval.json',
                  '--approval-sha256', 'manifest-sha', '--sdk', 'SDK', '--output', 'build']
        command_args = ('app-source', 'engine', 'approval.json', 'manifest-sha', 'SDK', 'build')
        self.assertEqual(lane.prepare_command(ublock, *command_args), [sys.executable, '-B', str(lane.REPO /
            'diagnostics/original-ublock-native/prepare-ublock-fixture.py'), *common])
        self.assertEqual(lane.prepare_command(quick, *command_args), [sys.executable, '-B', str(lane.HERE /
            'prepare-quick-fixture.py'), *common, '--repo', str(lane.REPO), '--fixture-sha256', lane.FIXTURE_SHA,
            '--runtime-guard-sha256', lane.GUARD_SHA])
        for recipe, directory, target, approved_loopback, timeout in (
            (quick, lane.HERE, 'run-quick-fixture.py', lane.LOOPBACK_SHA, 395),
            (ublock, lane.REPO / 'diagnostics/original-ublock-native', 'run-ublock-fixture.py',
             '15220fc209918dc07cd4d6ffbf924bd41afb44c73c90b3e3aade4a9a856e32cd', 900),
        ):
            with self.subTest(recipe=recipe.name):
                self.assertEqual(lane.runtime_command(recipe, 'package/receipt.json', 'package-sha', 'evidence'),
                    [sys.executable, '-B', str(directory / target), '--receipt', 'package/receipt.json',
                     '--receipt-sha256', 'package-sha', '--loopback-sha256', approved_loopback, '--evidence', 'evidence'])
                self.assertEqual(recipe.runtime_timeout, timeout)
        self.assertIn('resume.json', quick.evidence_files)
        self.assertNotIn('resume.json', ublock.evidence_files)
        self.assertIn('native-original-ublock.json', ublock.evidence_files)
        self.assertNotIn('native-original-ublock.json', quick.evidence_files)
        for arbitrary in ('all', '', 'ublock', '../run-ublock-fixture.py', 'engine-derived-ublock-diagnostic;exit'):
            with self.assertRaisesRegex(ValueError, 'fixed hosted diagnostic'):
                lane.select_recipe(arbitrary)

    def test_native_child_environment_excludes_dispatch_and_credentials(self):
        keep = {'PATH': '/usr/bin', 'HOME': '/fixture', 'TMPDIR': '/fixture/tmp', 'USER': 'runner', 'LOGNAME': 'runner',
                'LANG': 'C', 'DEVELOPER_DIR': '/sdk', 'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted',
                'RUNNER_OS': 'macOS', 'RUNNER_TEMP': '/fixture/cache'}
        environment = dict(keep, GH_TOKEN='example', GITHUB_TOKEN='example', ALCOVE_QUICK_ARTIFACT_TOKEN='example',
                           ALCOVE_QUICK_APPROVAL_B64='approval', ALCOVE_DERIVED_DIAGNOSTIC_SUITE='engine-derived-ublock-diagnostic')
        with patch.dict(os.environ, environment, clear=True):
            self.assertEqual(lane.diagnostic_environment(), keep)

    def test_fetch_receipt_cannot_be_reused_for_other_recipe(self):
        work = self.root / 'work'
        work.mkdir()
        manifest = work / 'approval.json'
        manifest.write_bytes(b'fixture approval')
        evidence = self.root / 'evidence'
        evidence.mkdir()
        digest = lane.digest(manifest)
        lane.write_json(evidence / 'fetch.json', {'status': 'authenticated', 'diagnostic': 'quick', 'approvalSHA256': digest})
        recipe = lane.select_recipe('engine-derived-ublock-diagnostic')
        with patch.object(lane.subprocess, 'run') as spawn:
            with self.assertRaisesRegex(ValueError, 'no successful fetch receipt'):
                lane.run(work, evidence, {}, digest, recipe)
        spawn.assert_not_called()

    def test_sidebar_motion_uses_only_the_fixed_recipe(self):
        recipe = lane.select_recipe('engine-derived-sidebar-motion')
        directory = lane.REPO / 'diagnostics/chromium-actual-native/sidebar-motion'
        self.assertEqual(recipe.preparer, lane.UBLOCK_DIR / 'prepare-ublock-fixture.py')
        self.assertEqual(recipe.runner, directory / 'run-sidebar-motion-fixture.py')
        self.assertEqual(recipe.loopback, directory / 'loopback_sidebar_motion.py')
        self.assertEqual(lane.digest(recipe.loopback), recipe.loopback_sha)
        self.assertEqual(lane.prepare_command(recipe, 'app', 'engine', 'manifest', 'sha', 'sdk', 'build')[-1],
                         '--sidebar-motion')
        self.assertEqual(lane.runtime_command(recipe, 'receipt', 'sha', 'evidence'),
                         [sys.executable, '-B', str(recipe.runner), '--receipt', 'receipt', '--receipt-sha256', 'sha',
                          '--loopback-sha256', recipe.loopback_sha, '--evidence', 'evidence'])
        native = lane.module(lane.UBLOCK_DIR / 'run-ublock-fixture.py')
        configured = native.RECIPE.MOTION_RECIPE
        other = native.RECIPE.SMOKE_RECIPE
        self.assertNotEqual(configured.bundle_id, other.bundle_id)
        self.assertNotEqual(configured.executable, other.executable)
        self.assertEqual(configured.compiler_options, ('-D', 'ALCOVE_DERIVED_SIDEBAR_MOTION'))
        self.assertEqual(other.compiler_options, ())
        ordinary = str(self.root / 'Sources/ChromiumPreview/main.swift')
        commands = [['swiftc', 'core.swift'], ['swiftc', 'app.swift', ordinary, '-o', 'owner']]
        inputs = list(configured.swift.values())
        native.RECIPE.use_diagnostic_entry(commands, self.root, inputs, native.require, configured.compiler_options)
        self.assertEqual(commands, [['swiftc', 'core.swift'],
                                   ['swiftc', 'app.swift', *inputs, '-o', 'owner', *configured.compiler_options]])

    def test_sidebar_archive_keeps_raw_allowed_evidence_and_excludes_other_files(self):
        directory = lane.REPO / 'diagnostics/chromium-actual-native/sidebar-motion'
        runner = lane.module(directory / 'run-sidebar-motion-fixture.py')
        capture = self.root / 'capture'
        capture.mkdir()
        artifact = self.root / 'sidebar-motion-capture.zip'
        png = b'raw evidence' * 20000
        (capture / '000-pinned-start.png').write_bytes(png)
        (capture / 'motion.json').write_bytes(b'{"verdict":"measured-red"}\n')
        (capture / 'engine-profile').mkdir()
        (capture / 'engine-profile' / 'motion.json').write_bytes(b'unrelated')
        (capture / 'private-input.json').write_bytes(b'unrelated')
        (capture / 'post-stream-restored.png').symlink_to(capture / 'private-input.json')
        files, issues = runner.archive_capture(capture, artifact)
        with zipfile.ZipFile(artifact) as raw:
            self.assertEqual(set(raw.namelist()), {'000-pinned-start.png', 'motion.json'})
            self.assertEqual(raw.read('000-pinned-start.png'), png)
        self.assertEqual(files['000-pinned-start.png']['sha256'], lane.hashlib.sha256(png).hexdigest())
        self.assertEqual([issue['file'] for issue in issues], ['post-stream-restored.png'])
        target = self.root / 'retained.zip'
        retained = lane.retain_motion_capture(artifact, target)
        self.assertEqual(target.read_bytes(), artifact.read_bytes())
        self.assertEqual(retained['sha256'], lane.digest(artifact))

    def test_sidebar_archive_transport_refuses_symlinks_and_oversize(self):
        source = self.root / 'source.zip'
        target = self.root / 'evidence.zip'
        source.symlink_to(target)
        with self.assertRaises(OSError):
            lane.retain_motion_capture(source, target)
        source.unlink()
        with source.open('xb') as stream:
            stream.truncate(48 * 1024 * 1024 + 1)
        with self.assertRaisesRegex(ValueError, 'Invalid raw sidebar capture archive'):
            lane.retain_motion_capture(source, target)
        self.assertFalse(target.exists())

    def test_sidebar_loopback_serves_only_the_exact_legacy_stimulus(self):
        server = lane.module(lane.REPO / 'diagnostics/chromium-actual-native/sidebar-motion/loopback_sidebar_motion.py')
        token = 'a' * 32
        self.assertEqual(server.requested_document('/motion?run=' + token, token), 'motion')
        self.assertEqual(server.requested_document('/blank?run=' + token, token), 'blank')
        for path in ('/motion', '/motion?run=' + token + '&extra=1', '/motion?run=' + 'b' * 32):
            self.assertIsNone(server.requested_document(path, token))
        self.assertEqual(lane.hashlib.sha256(server.MOTION_HTML).hexdigest(),
                         'a4d754614533daf6cd05df859c580a23be0f18a9a8fa773656e78e14c018959c')

    def test_sidebar_verdict_distinguishes_measured_red_from_missing_evidence(self):
        directory = lane.REPO / 'diagnostics/chromium-actual-native/sidebar-motion'
        runner = lane.module(directory / 'run-sidebar-motion-fixture.py')
        capture = self.root / 'capture'
        capture.mkdir()
        token, origin = 'a' * 32, 'http://127.0.0.1:12345'
        observed = {'origin': origin, 'token': token, 'overflows': 0, 'requests': ['blank', 'motion']}
        owner = {'pid': 77, 'exit': 1}
        empty_checks = {f'{phase} {runner.PHASE_CRITERIA[0]}' for phase in runner.PHASES}
        native = {
            'ownedProcessID': 77, 'ownedWindowID': 88, 'contentScope': 'currentProcess',
            'permissionsRequested': False, 'screenRecordingStateUnchanged': True, 'productQualified': False,
            'bootstrapNormalWindowID': 89, 'bootstrapNormalClosed': True,
            'normalStartup': {'keyReads': 1, 'metadataRootExists': True},
            'privateProfileDirectory': 'Alcove-00000000-0000-0000-0000-000000000001',
            'requestedOuterWindowSize': [1000, 650],
            'captureConfiguration': {'width': 600, 'height': 390, 'minimumFrameInterval': 1 / 60, 'queueDepth': 8,
                                     'showsCursor': False, 'pixelFormat': int.from_bytes(b'BGRA', 'big')},
            'sharedCriteria': [{'id': name, 'passed': name not in empty_checks} for name in runner.SHARED_CRITERIA],
            'privateStoreCriterion': {'id': runner.PRIVATE_CRITERION, 'passed': True, 'keyReads': 0, 'metadataRootExists': False},
            'legacyWebKitOnly': list(runner.WEBKIT_CRITERIA), 'streamErrors': [],
            'pinnedReferenceAligned': True, 'pinnedReferenceRulerReadable': True,
            'verdict': 'measured-red', 'stage': 'complete',
            'events': [{'phase': phase, 'hostTime': index + 1, 'targetPinned': phase != 'hiding'}
                       for index, phase in enumerate(('pinned-start', 'hiding', 'showing'))],
            'captureIntegrity': {'completeSeen': 0, 'accepted': 0, 'invalidComplete': 0,
                                 'overflow': 0, 'retentionFailures': 0},
            'images': [],
        }
        for name in runner.REFERENCE_IMAGES:
            raw = runner.PNG_HEADER + (600).to_bytes(4, 'big') + (390).to_bytes(4, 'big') + b'\0' * 12
            (capture / name).write_bytes(raw)
            pinned = name == 'pinned-reference.png'
            data = {'file': name, 'ownedWindowID': 88, 'ownedProcessID': 77, 'sha256': lane.hashlib.sha256(raw).hexdigest(),
                    'contentScope': 'currentProcess', 'permissionsRequested': False, 'captureStarted': 0 if pinned else 4,
                    'captureCompleted': 0.5 if pinned else 4.5, 'method': 'SCScreenshotManager.desktopIndependentWindow'}
            if pinned:
                data['aligned'] = True
                data['rulerReadable'] = True
            lane.write_json(capture / (name.removesuffix('.png') + '.json'), data)
            native['images'].append(data)
        lane.write_json(capture / 'motion.json', native)
        lane.write_json(capture / 'paint-frames.json', [])
        lane.write_json(capture / 'marker-calibration.json', {})
        files, issues = runner.archive_capture(capture, self.root / 'captured.zip')
        self.assertEqual(issues, [])
        failed, aligned = runner.verify_measured_capture(capture, files, native, owner, observed, origin, token)
        self.assertEqual(set(failed), empty_checks)
        self.assertTrue(aligned)
        with self.assertRaisesRegex(ValueError, 'exit and verdict'):
            runner.verify_measured_capture(capture, files, native, dict(owner, exit=0), observed, origin, token)
        changed = deepcopy(native)
        changed['captureIntegrity']['overflow'] = 1
        with self.assertRaisesRegex(ValueError, 'omissions'):
            runner.verify_measured_capture(capture, files, changed, owner, observed, origin, token)
        changed = deepcopy(native)
        changed['images'][0]['sha256'] = None
        with self.assertRaisesRegex(ValueError, 'conflicting receipt'):
            runner.verify_measured_capture(capture, files, changed, owner, observed, origin, token)
        with self.assertRaisesRegex(ValueError, 'measured navigation'):
            runner.verify_measured_capture(capture, files, native, owner,
                                           dict(observed, requests=['motion', 'motion']), origin, token)
        changed = deepcopy(native)
        changed['privateStoreCriterion']['metadataRootExists'] = True
        with self.assertRaisesRegex(ValueError, 'Private-store verdict'):
            runner.verify_measured_capture(capture, files, changed, owner, observed, origin, token)
        changed = deepcopy(native)
        changed['sharedCriteria'][0]['id'] = 'replacement criterion'
        with self.assertRaisesRegex(ValueError, 'exact 33 shared'):
            runner.verify_measured_capture(capture, files, changed, owner, observed, origin, token)
        changed = deepcopy(native)
        for check in changed['sharedCriteria']:
            check['passed'] = True
        changed['verdict'] = 'measured-pass'
        with self.assertRaisesRegex(ValueError, 'complete raw phase population'):
            runner.verify_measured_capture(capture, files, changed, dict(owner, exit=0), observed, origin, token)
        pinned = next(item for item in native['images'] if item['file'] == 'pinned-reference.png')
        pinned['aligned'] = False
        native['pinnedReferenceAligned'] = False
        lane.write_json(capture / 'pinned-reference.json', pinned)
        failed, aligned = runner.verify_measured_capture(capture, files, native, owner, observed, origin, token)
        self.assertEqual(set(failed), empty_checks)
        self.assertFalse(aligned)

    def test_core_smoke_uses_only_the_fixed_recipe(self):
        selected = lane.select_recipe('engine-derived-core-smoke')
        self.assertEqual(selected.preparer, lane.UBLOCK_DIR / 'prepare-ublock-fixture.py')
        self.assertEqual(selected.runner, lane.UBLOCK_DIR / 'run-ublock-fixture.py')
        self.assertEqual(selected.loopback, lane.CORE_SMOKE_DIR / 'loopback_core_smoke.py')
        self.assertEqual(lane.digest(selected.loopback), selected.loopback_sha)
        self.assertEqual(lane.prepare_command(selected, 'app', 'engine', 'manifest', 'sha', 'sdk', 'build')[-1],
                         '--core-smoke')
        self.assertEqual(lane.runtime_command(selected, 'receipt', 'sha', 'evidence')[-1], '--core-smoke')
        self.assertEqual(selected.runtime_timeout, 235)
        self.assertIn('native-core-smoke.json', selected.evidence_files)
        self.assertNotIn('native-original-ublock.json', selected.evidence_files)
        self.assertNotIn('resume.json', selected.evidence_files)

    def test_shared_runner_rejects_cross_diagnostic_receipts(self):
        runner = lane.module(lane.UBLOCK_DIR / 'run-ublock-fixture.py')
        ublock = runner.RECIPE.UBLOCK_RECIPE
        smoke = runner.RECIPE.SMOKE_RECIPE
        for produced, selected in ((ublock, smoke), (smoke, ublock)):
            package = self.root / 'receipt.json'
            lane.write_json(package, {
                'diagnosticOnly': True, 'engineExecuted': False, 'bundleSealed': False, produced.qualification: False,
                'executable': produced.executable, 'bundleIdentifier': produced.bundle_id, 'compilerExits': [0, 0],
                'appSourceCommit': '1' * 40, 'sdkSettingsSHA256': '2' * 64,
            })
            with self.assertRaisesRegex(ValueError, 'reviewed diagnostic build'):
                runner.checked_bundle(package, lane.digest(package), selected)

    def test_smoke_page_and_http_binding_are_independently_checked(self):
        from copy import deepcopy
        from uuid import UUID

        checks = lane.module(lane.CORE_SMOKE_DIR / 'check_core_smoke.py')
        server = lane.module(lane.CORE_SMOKE_DIR / 'loopback_core_smoke.py')
        token, origin, pid = 'a' * 32, 'http://127.0.0.1:41791', 19
        self.assertEqual(server.requested_step('/smoke/first?run=' + token, token), 'first')
        self.assertIsNone(server.requested_step('/smoke/first?run=' + token + '&extra=1', token))
        self.assertIsNone(server.requested_step('/smoke/first?run=' + 'b' * 32, token))
        self.assertEqual(server.received_cookie(['other=value; alcove_smoke=private']), 'private')
        self.assertEqual(server.received_cookie([]), 'empty')
        for damaged in (['alcove_smoke'], ['alcove_smoke =normal'], ['alcove_smoke=private; alcove_smoke=private'],
                        ['alcove_smoke=normal', 'alcove_smoke=private'], ['other=, alcove_smoke=private']):
            self.assertEqual(server.received_cookie(damaged), 'unexpected')
        self.assertIn(f'Alcove Smoke {token} first #1', server.page(token, 'first', 1, 'empty').decode())
        pages = []
        requests = {}
        groups = ('initial', 'reopened', 'private', 'fresh')
        windows = dict(zip(groups, (41, 44, 45, 46)))
        tabs = dict(zip(groups, (35, 37, 38, 39)))
        for index, (step, group, cookies, local, drafts) in enumerate(checks.PAGES):
            owner = str(UUID(int=groups.index(group) + 1))
            profile = str(UUID(int=10))
            storage = profile if group in groups[:2] else str(UUID(int=11 if group == 'private' else 12))
            serial = 2 if index == 5 else 1
            cookie, draft = cookies[0], drafts[0]
            pages.append({'step': step, 'owner': owner, 'profile': profile, 'profileDirectory': 'Alcove-' + storage,
                          'isPrivate': group in groups[2:], 'status': 200, 'tab': 36 if step == 'extra' else tabs[group],
                          'windowNumber': windows[group],
                          'document': max(1, index), 'serial': serial, 'cookie': cookie, 'localStorage': local,
                          'draft': draft, 'title': f'Alcove Smoke {token} {step} #{serial} cookie={cookie} local={local} draft={draft}'})
            requests[step, serial] = {'step': step, 'serial': serial, 'cookie': cookie}
        native = {'pid': pid, 'token': token, 'origin': origin, 'productQualified': False, 'nativePassed': True,
                  'draftMouseDeliveries': 1, 'draftKeyDeliveries': 1,
                  'checks': [{'id': name, 'passed': True} for name in checks.CHECKS],
                  'keys': [{'command': command, 'enabled': True, 'deliveries': 1,
                            'windowNumber': number} for command, number in
                           zip(checks.COMMANDS, [41] * 6 + [0, 44, 45, 44])],
                  'pages': pages}
        http = {'origin': origin, 'token': token, 'requests': list(requests.values())}
        checks.check_observations(native, http, pid, origin, token)

        duplicate = deepcopy(native)
        duplicate['keys'][0]['deliveries'] = 2
        with self.assertRaisesRegex(ValueError, 'owned key action'):
            checks.check_observations(duplicate, http, pid, origin, token)
        wrong_window = deepcopy(native)
        wrong_window['keys'][8]['windowNumber'] = windows['reopened']
        with self.assertRaisesRegex(ValueError, 'keys targeted a different window'):
            checks.check_observations(wrong_window, http, pid, origin, token)
        mismatched = deepcopy(http)
        mismatched['requests'][2]['cookie'] = 'empty'
        with self.assertRaisesRegex(ValueError, 'owned HTTP request'):
            checks.check_observations(native, mismatched, pid, origin, token)
        inherited = deepcopy(native)
        inherited['pages'][-1]['profileDirectory'] = inherited['pages'][8]['profileDirectory']
        with self.assertRaisesRegex(ValueError, 'private parent identity'):
            checks.check_observations(inherited, http, pid, origin, token)
        stale = deepcopy(native)
        stale['pages'][3]['document'] = stale['pages'][2]['document']
        with self.assertRaisesRegex(ValueError, 'Draft, history, reload'):
            checks.check_observations(stale, http, pid, origin, token)


if __name__ == '__main__':
    unittest.main()
