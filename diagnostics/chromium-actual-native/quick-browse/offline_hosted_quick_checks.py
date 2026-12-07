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


if __name__ == '__main__':
    unittest.main()
