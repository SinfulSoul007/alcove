import importlib.util
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
try:
    from result import classify, compare, runtime_allowed
except ModuleNotFoundError:
    classify = compare = runtime_allowed = None

class OutcomeChecks(unittest.TestCase):
    def baseline(self):
        return dict(nativeExit=0, timedOut=False, inputsUnchanged=True, imagesAuthenticated=True,
            allMeasuredFramesRetained=True, ownedCapture=True, privacyPreserved=True,
            checks=43, passes=43, reportedFailures=0, failures=[])

    def result(self, record):
        self.assertIsNotNone(classify, 'Explicit invalid/pixel-red/pass classification is missing')
        return classify(record)

    def test_complete_pass(self):
        self.assertEqual(self.result(self.baseline()), 'pass')

    def test_only_measured_pixel_failures_are_red(self):
        record = self.baseline()
        record.update(nativeExit=1, passes=42, reportedFailures=1,
            failures=['FAIL: hiding keeps actual right-anchored document pixels aligned with the page boundary'])
        self.assertEqual(self.result(record), 'pixel-red')

    def test_invalid_evidence_cannot_be_red_or_pass(self):
        cases = [('timedOut', True), ('inputsUnchanged', False), ('imagesAuthenticated', False),
            ('allMeasuredFramesRetained', False), ('ownedCapture', False), ('privacyPreserved', False),
            ('checks', 42), ('passes', 42), ('nativeExit', 2), ('reportedFailures', 1)]
        for field, value in cases:
            with self.subTest(field=field):
                record = self.baseline(); record[field] = value
                self.assertEqual(self.result(record), 'invalid')

    def test_failed_prerequisite_is_not_pixel_red(self):
        record = self.baseline()
        record.update(nativeExit=1, passes=42, reportedFailures=1,
            failures=['FAIL: Normal sidebar motion is enabled in the disposable process'])
        self.assertEqual(self.result(record), 'invalid')

    def test_attribution_needs_valid_red_control(self):
        self.assertIsNotNone(compare, 'Paired attribution is missing')
        self.assertEqual(compare('pixel-red', 'pass'), 'supported')
        self.assertEqual(compare('pass', 'pass'), 'control-not-reproduced')
        self.assertEqual(compare('invalid', 'pass'), 'inconclusive')
        self.assertEqual(compare('pixel-red', 'invalid'), 'inconclusive')
        self.assertEqual(compare('pixel-red', 'pixel-red'), 'candidate-red')

    def test_runtime_environment_contract(self):
        self.assertIsNotNone(runtime_allowed)
        env = dict(GITHUB_ACTIONS='true', RUNNER_ENVIRONMENT='github-hosted', RUNNER_OS='macOS',
            DEVELOPER_DIR='/Applications/Xcode_26.5.app/Contents/Developer')
        self.assertTrue(runtime_allowed(env, '26.6', 'arm64'))
        for key in env:
            changed = dict(env); changed[key] = 'wrong'
            self.assertFalse(runtime_allowed(changed, '26.6', 'arm64'))
        self.assertFalse(runtime_allowed(env, '15.7', 'arm64'))
        self.assertFalse(runtime_allowed(env, '26.6', 'x86_64'))

    def test_unsupported_runtime_stops_before_compilation(self):
        original_run = subprocess.run
        def intercept(command, *args, **kwargs):
            if command[0] == 'xcrun':
                raise AssertionError('Unsupported runtime reached compiler/SDK work')
            return original_run(command, *args, **kwargs)
        with patch.dict(os.environ, GITHUB_ACTIONS='false', RUNNER_ENVIRONMENT='', RUNNER_OS=''), \
             patch.object(sys, 'argv', [str(HERE/'run.py'), 'control']), \
             patch.object(subprocess, 'run', side_effect=intercept):
            with self.assertRaises(SystemExit) as raised:
                runpy.run_path(str(HERE/'run.py'), run_name='__main__')
            self.assertNotEqual(raised.exception.code, 0)

    def test_actual_compile_receipts_include_core_products(self):
        repo = HERE.parents[1]
        for variant in ['control', 'isolated']:
            with self.subTest(variant=variant):
                receipt = json.loads((repo/'.build/sidebar-host-transaction'/variant/'compile-only-receipt.json').read_text())
                products = receipt.get('runtimeDependencies', {})
                self.assertTrue(any(name.endswith('/libBrowserCore.dylib') for name in products))
                self.assertTrue(any(name.endswith('/BrowserCore.swiftmodule') for name in products))

if __name__ == '__main__': unittest.main()
