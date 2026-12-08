"""Exercise the Quick diagnostic supervisor with owned stdlib processes."""
import importlib.util
import os
from pathlib import Path
import shlex
import signal
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch


RUNNER = Path(__file__).resolve().parents[1] / 'chromium-actual-native/quick-browse/run-quick-fixture.py'
SPEC = importlib.util.spec_from_file_location('quick_fixture_supervisor', RUNNER)
QUICK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QUICK)


class QuickSupervisorChecks(unittest.TestCase):
    def run_owned_phase(self, program, timeout):
        with tempfile.TemporaryDirectory(prefix='quick-owned-process-check-') as directory:
            root = Path(directory)
            script = root / 'owned_child.py'
            script.write_text(textwrap.dedent(program))
            entry = root / 'owned-python'
            command = shlex.join([sys.executable, '-I', str(script)])
            entry.write_text(f'#!/bin/sh\nexec {command}\n')
            entry.chmod(0o700)
            with patch.object(QUICK, 'PHASE_TIMEOUT', timeout, create=True):
                result = QUICK.phase_result('create', {'rootPath': str(root), 'urls': {}}, entry, root, {})
            return result, (root / 'create-start.log').read_bytes(), (root / 'create-tail.log').read_bytes()

    def test_descendant_completes_term_grace_after_owner_exits(self):
        result, prefix, _ = self.run_owned_phase(r'''
            import os
            import signal
            import time

            read_ready, write_ready = os.pipe()
            if os.fork():
                os.close(write_ready)
                os.read(read_ready, 1)
                os._exit(0)
            os.close(read_ready)

            def stop(_signal, _frame):
                time.sleep(0.2)
                os.write(1, b'owned descendant completed TERM\n')
                os._exit(0)

            signal.signal(signal.SIGTERM, stop)
            os.write(write_ready, b'R')
            time.sleep(3)
        ''', timeout=4)
        self.assertEqual(result['childExit'], 0)
        self.assertFalse(result['timedOut'])
        self.assertIn(b'owned descendant completed TERM\n', prefix)

    def test_timeout_kills_holding_descendant_and_preserves_bounded_logs(self):
        result, prefix, tail = self.run_owned_phase(r'''
            import os
            import signal
            import time

            read_ready, write_ready = os.pipe()
            if os.fork():
                os.close(write_ready)
                os.read(read_ready, 1)
                time.sleep(8)
                os._exit(0)
            os.close(read_ready)
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            os.write(1, b'owned prefix\n' + b'B' * (384 * 1024) + b'\nowned tail\n')
            os.write(write_ready, b'R')
            time.sleep(15)
        ''', timeout=4)
        self.assertTrue(result['timedOut'])
        self.assertEqual(result['childExit'], -signal.SIGTERM)
        self.assertGreater(result['logBytes'], 384 * 1024)
        self.assertLessEqual(len(prefix), 128 * 1024)
        self.assertLessEqual(len(tail), 128 * 1024)
        self.assertTrue(prefix.startswith(b'owned prefix\n'))
        self.assertTrue(tail.endswith(b'\nowned tail\n'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
