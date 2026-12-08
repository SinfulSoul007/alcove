"""Test the driver's exact known-file repair in owned temporary directories."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).resolve().parent / 'fixtures/helium-series'
SPEC = importlib.util.spec_from_file_location('hosted_driver', ROOT / 'scripts/build-hosted-derived-engine.py')
DRIVER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(DRIVER)
GIT = '/usr/bin/git'
TARGET = 'chrome/browser/resources/settings/appearance_page/appearance_behavior_page.html'
PATCH = 'engine/patches/chromium-helium-behavior-switches-off.patch'
BEFORE = (FIXTURES / 'appearance_behavior_page.html').read_bytes()
AFTER_SHA256 = '235a0ff6aac05ca4adf4166d41ecace5361aefe9dee86bd04b25f3c306fc2a84'
PATCH_BYTES = (FIXTURES / 'chromium-helium-behavior-switches-off.patch').read_bytes()


def sha(data):
    return hashlib.sha256(data).hexdigest()


class RepairChecks(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='alcove-exact-replay-')
        self.addCleanup(temporary.cleanup)
        scratch = Path(temporary.name).resolve()
        evidence = scratch / 'evidence'
        evidence.mkdir()
        self.builder = DRIVER.Builder(scratch / 'work', evidence, 'full')
        self.source = self.builder.src / TARGET
        self.captured = self.builder.build / 'series-base' / TARGET
        self.patch = self.builder.ardia / PATCH
        for path, data in ((self.source, BEFORE), (self.captured, BEFORE), (self.patch, PATCH_BYTES)):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        self.commands = []
        self.builder.run = self.only_owned_apply

    def only_owned_apply(self, name, args, *, cwd, locked):
        self.assertEqual(name, '04-ensure-helium-behavior-patch')
        self.assertEqual(tuple(args), (GIT, 'apply', '--whitespace=error', self.patch))
        self.assertEqual(cwd, self.builder.src)
        self.assertTrue(locked)
        self.commands.append(name)
        self.apply_stock_patch()

    def apply_stock_patch(self):
        # Only Git's strict apply runs, on the two fixture files in our temporary tree.
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1')
        subprocess.run([GIT, 'apply', '--whitespace=error', self.patch], cwd=self.builder.src,
                       env=env, check=True, capture_output=True, timeout=5)

    def proof(self):
        return json.loads((self.builder.evidence / 'build.json').read_bytes())['heliumBehaviorPatch']

    def test_exact_preimage_applies_existing_stock_patch(self):
        self.builder.ensure_helium_behavior_patch()
        self.assertEqual(sha(self.source.read_bytes()), AFTER_SHA256)
        self.assertEqual(len(self.commands), 1)
        proof = self.proof()
        self.assertEqual(proof['mode'], 'strict-forward')
        self.assertEqual(proof['patchSHA256'], sha(PATCH_BYTES))
        self.assertEqual(proof['capturedSHA256'], sha(BEFORE))
        self.assertEqual(proof['beforeSHA256'], sha(BEFORE))
        self.assertEqual(proof['afterSHA256'], AFTER_SHA256)

    def test_already_exact_postimage_is_preserved(self):
        self.apply_stock_patch()
        exact_postimage = self.source.read_bytes()
        self.builder.ensure_helium_behavior_patch()
        self.assertEqual(self.source.read_bytes(), exact_postimage)
        self.assertEqual(sha(exact_postimage), AFTER_SHA256)
        self.assertEqual(self.commands, [])
        proof = self.proof()
        self.assertEqual(proof['mode'], 'already-correct')
        self.assertEqual(proof['beforeSHA256'], AFTER_SHA256)
        self.assertEqual(proof['afterSHA256'], AFTER_SHA256)

    def test_refuses_unrecognized_live_bytes_base_or_stock_patch(self):
        for path, initial in ((self.source, BEFORE), (self.captured, BEFORE), (self.patch, PATCH_BYTES)):
            with self.subTest(path=path.name):
                path.write_bytes(b'unrecognized owned input')
                with self.assertRaisesRegex(DRIVER.BuildError, 'Helium behavior'):
                    self.builder.ensure_helium_behavior_patch()
                self.assertEqual(path.read_bytes(), b'unrecognized owned input')
                self.assertEqual(self.commands, [])
                self.assertEqual(self.proof()['mode'], 'refused')
                path.write_bytes(initial)


if __name__ == '__main__':
    unittest.main(verbosity=2)
