"""Exercise uBlock diagnostic supervision with owned stdlib-only fixtures."""
from copy import deepcopy
import importlib.util
import json
import os
from pathlib import Path
import signal
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid


RUNNER = Path(__file__).resolve().parents[1] / 'original-ublock-native/run-ublock-fixture.py'
SPEC = importlib.util.spec_from_file_location('original_ublock_supervisor', RUNNER)
SUPERVISOR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SUPERVISOR)


class SupervisorChecks(unittest.TestCase):
    def test_disposable_runtime_requires_opted_in_non_ci_mac_and_no_guest_compiler(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(SUPERVISOR.platform, 'system', return_value='Darwin'), \
             patch.object(SUPERVISOR.platform, 'machine', return_value='arm64'), patch.object(os, 'getuid', return_value=501), \
             patch.object(os, 'geteuid', return_value=501), patch.object(SUPERVISOR.subprocess, 'check_output') as command:
            with self.assertRaisesRegex(ValueError, 'ALCOVE_DISPOSABLE_MAC'):
                SUPERVISOR.disposable_mac_tools()
            os.environ['ALCOVE_DISPOSABLE_MAC'] = '1'
            for marker in SUPERVISOR.CI_MARKERS:
                with patch.dict(os.environ, {marker: 'false'}), self.assertRaisesRegex(ValueError, 'outside CI'):
                    SUPERVISOR.disposable_mac_tools()
            for field, value in (('system', 'Linux'), ('machine', 'x86_64')):
                with patch.object(SUPERVISOR.platform, field, return_value=value), self.assertRaisesRegex(ValueError, 'silicon'):
                    SUPERVISOR.disposable_mac_tools()
            with patch.object(os, 'getuid', return_value=0), patch.object(os, 'geteuid', return_value=0), \
                 self.assertRaisesRegex(ValueError, 'non-root'):
                SUPERVISOR.disposable_mac_tools()
            command.assert_not_called()
            command.return_value = '26.5\n'
            self.assertEqual(SUPERVISOR.disposable_mac_tools()['executionTarget'], 'disposable-mac')
            command.assert_called_once_with(['/usr/bin/sw_vers', '-productVersion'],
                                            env={'PATH': SUPERVISOR.DISPOSABLE_PATH}, text=True, timeout=15)
            command.return_value = '15.7\n'
            with self.assertRaisesRegex(ValueError, 'macOS 26'):
                SUPERVISOR.disposable_mac_tools()

    def test_non_hosted_invocation_is_refused_before_tool_queries(self):
        with patch.dict(os.environ, {'GITHUB_ACTIONS': 'false'}, clear=True), \
             patch.object(SUPERVISOR.subprocess, 'check_output', side_effect=AssertionError('unexpected tool')):
            with self.assertRaisesRegex(ValueError, 'hosted'):
                SUPERVISOR.runner_tools()

    def test_unapproved_or_foreign_receipt_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            receipt = Path(directory).resolve() / 'receipt.json'
            payload = json.dumps({'executable': 'AlcoveChromiumDerived'}).encode()
            receipt.write_bytes(payload)
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                SUPERVISOR.checked_bundle(receipt, '0' * 64)
            with self.assertRaisesRegex(ValueError, 'diagnostic build'):
                SUPERVISOR.checked_bundle(receipt, SUPERVISOR.SOURCE.digest(payload))
            link = receipt.with_name('symlink.json')
            link.symlink_to(receipt)
            with self.assertRaises(OSError):
                SUPERVISOR.checked_bundle(link, SUPERVISOR.SOURCE.digest(payload))

    def test_supervisor_caps_logs_and_retires_owned_descendant_on_timeout(self):
        program = (
            'import os, signal, time\n'
            'child = os.fork()\n'
            'if child == 0:\n'
            '    signal.signal(signal.SIGTERM, signal.SIG_IGN)\n'
            '    os.write(1, b"owned-child-ready\\n" + b"c" * (384 * 1024))\n'
            'time.sleep(20)\n'
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            child = SUPERVISOR.OwnedProcess([sys.executable, '-I', '-c', program], root, {})
            try:
                self.assertEqual(child.first_line(seconds=3), b'owned-child-ready')
                deadline = time.monotonic() + 3
                while child.total <= 384 * 1024 and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertFalse(child.wait(seconds=0.1))
            finally:
                result = child.finish(root, 'owned', signal.SIGTERM)
            self.assertTrue(result['logDrained'])
            self.assertGreater(result['logBytes'], 384 * 1024)
            self.assertLessEqual((root / 'owned-start.log').stat().st_size, SUPERVISOR.LOG_LIMIT)
            self.assertLessEqual((root / 'owned-tail.log').stat().st_size, SUPERVISOR.LOG_LIMIT)
            self.assertEqual(result['exit'], -signal.SIGTERM)

    def test_already_exited_owner_retains_success_and_output(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            owner = SUPERVISOR.OwnedProcess([sys.executable, '-I', '-c', 'print("owned complete")'], root, {})
            try:
                self.assertTrue(owner.wait(seconds=3))
            finally:
                result = owner.finish(root, 'clean', signal.SIGTERM)
            self.assertEqual(result['exit'], 0)
            self.assertTrue(result['logDrained'])
            self.assertEqual((root / 'clean-start.log').read_bytes(), b'owned complete\n')

    def test_helper_can_flush_after_owner_exits(self):
        program = (
            'import os, signal, time\n'
            'ready, notify = os.pipe()\n'
            'if os.fork() != 0:\n'
            '    os.close(notify)\n'
            '    os._exit(0 if os.read(ready, 1) == b"1" else 1)\n'
            'os.close(ready)\n'
            'def on_term(_signum, _frame):\n'
            '    time.sleep(0.2)\n'
            '    os.write(1, b"owned helper completed\\n")\n'
            '    os._exit(0)\n'
            'signal.signal(signal.SIGTERM, on_term)\n'
            'os.write(notify, b"1")\n'
            'os.close(notify)\n'
            'time.sleep(20)\n'
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            owner = SUPERVISOR.OwnedProcess([sys.executable, '-I', '-c', program], root, {})
            try:
                self.assertTrue(owner.wait(seconds=3))
                self.assertTrue(owner.reader.is_alive())
            finally:
                result = owner.finish(root, 'retired-owner', signal.SIGTERM)
            self.assertEqual(result['exit'], 0)
            self.assertTrue(result['logDrained'])
            self.assertEqual((root / 'retired-owner-start.log').read_bytes(), b'owned helper completed\n')

    def test_native_and_independent_http_records_must_agree(self):
        normal = [str(uuid.uuid4()) for _ in range(2)]
        private = [str(uuid.uuid4()) for _ in range(3)]
        fresh = [str(uuid.uuid4()) for _ in range(3)]
        normal.append(normal[1])
        server = {'origin': 'http://127.0.0.1:12345', 'requests': {}}
        report = {
            'process': 812, 'release': '1.77.0', 'releaseArchiveBytes': 6225338,
            'releaseSHA256': '914f33995161f6c931a07390cd8d5985bf23f10299369c642a8bfb8e298ec8ab',
            'extensionID': 'a' * 32, 'consentActions': list(SUPERVISOR.CONSENT),
            'catalogTransitions': list(SUPERVISOR.CATALOG), 'probes': [],
        }
        for index, (step, group, allowed) in enumerate(SUPERVISOR.PROBES):
            owner, profile, storage = {'normal': normal, 'private': private, 'fresh': fresh}[group]
            token = f'{index:032x}'
            requests = {'page': 1, 'control': 1, 'ad': int(allowed)}
            server['requests'][token] = requests
            report['probes'].append({
                'step': step, 'token': token, 'owner': owner, 'profile': profile,
                'profileDirectory': 'Alcove-' + storage, 'privateWindow': group != 'normal', 'tab': index + 1,
                'document': 1, 'title': f'Alcove uBlock {token} control=loaded ad={"loaded" if allowed else "error"}',
                'allowedExpected': allowed, 'requests': {'token': token, **requests},
            })
        SUPERVISOR.check_observations(report, server, 812, server['origin'])
        with self.assertRaisesRegex(ValueError, 'PID'):
            SUPERVISOR.check_observations(report, server, 999, server['origin'])
        with self.assertRaisesRegex(ValueError, 'origin'):
            SUPERVISOR.check_observations(report, server, 812, 'http://127.0.0.1:12346')
        bad_http = deepcopy(server)
        bad_http['requests'][f'{2:032x}']['ad'] = 1
        with self.assertRaisesRegex(ValueError, 'request counts'):
            SUPERVISOR.check_observations(report, bad_http, 812, server['origin'])
        bad_report = deepcopy(report)
        bad_report['probes'][-1]['profileDirectory'] = report['probes'][1]['profileDirectory']
        with self.assertRaisesRegex(ValueError, 'distinct'):
            SUPERVISOR.check_observations(bad_report, server, 812, server['origin'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
