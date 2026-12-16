"""Child lifetime checks for both the hosted and Mac developer-tools Python."""
import errno
import importlib.util
import os
from pathlib import Path
import signal
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


RUNNER = Path(__file__).resolve().parents[1] / 'original-ublock-native/run-ublock-fixture.py'
SPEC = importlib.util.spec_from_file_location('ublock_process_checks', RUNNER)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class ProcessChecks(unittest.TestCase):
    def test_unsupported_python_stops_before_querying_tools_or_launching(self):
        with patch.object(os, 'waitid', None, create=True), patch.object(MODULE.select, 'kqueue', None, create=True), \
             patch.object(MODULE, 'runner_tools', side_effect=AssertionError('tool query')), \
             patch.object(MODULE.subprocess, 'Popen', side_effect=AssertionError('unexpected child')):
            options = SimpleNamespace(core_smoke=False, sidebar_motion=False, local_producer=False, verify_only=False)
            with self.assertRaisesRegex(ValueError, 'os.waitid'):
                MODULE.run(options)
            with self.assertRaisesRegex(ValueError, 'os.waitid'):
                MODULE.OwnedProcess([], None, {})

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS kqueue')
    def test_command_line_tools_python_preserves_an_exited_owner_for_cleanup(self):
        with patch.object(os, 'waitid', None, create=True), tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            program = 'import time,sys; print("started",flush=True); time.sleep(0.35); sys.exit(7)'
            owner = MODULE.OwnedProcess([sys.executable, '-I', '-c', program], root, {})
            try:
                self.assertEqual(owner.observer, 'kqueue')
                self.assertEqual(owner.first_line(3), b'started')
                self.assertFalse(owner.exited())
                self.assertTrue(owner.wait(5))
                self.assertTrue(owner.exited())
                self.assertIsNone(owner.process.returncode)
            finally:
                result = owner.finish(root, 'owner', signal.SIGTERM)
            self.assertEqual(result['exit'], 7)
            self.assertTrue(result['logDrained'])

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS kqueue')
    def test_other_registration_errors_are_not_treated_as_a_clean_exit(self):
        with patch.object(MODULE.select, 'kqueue') as make_queue:
            make_queue.return_value.control.return_value = [
                SimpleNamespace(flags=MODULE.select.KQ_EV_ERROR, data=errno.EINVAL)]
            with self.assertRaises(OSError) as caught:
                MODULE.mac_child_exited(123)
            self.assertEqual(caught.exception.errno, errno.EINVAL)
            make_queue.return_value.close.assert_called_once()


if __name__ == '__main__':
    unittest.main()
