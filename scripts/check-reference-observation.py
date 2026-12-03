from pathlib import Path
import json
import os
import sys
import tempfile
import unittest
from reference_observation import observations, run_cleanup

class ObservationChecks(unittest.TestCase):
    def fixture(self, folder):
        p=Path(folder)
        (p/'frame.png').write_bytes(b'')
        (p/'discovery.json').write_text(json.dumps({'success':True,'images':[{'file':'frame.png','sha256':'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'}]}))
        (p/'cleanup.json').write_text(json.dumps({'matchedBefore':0,'remaining':0,'results':[]}))
        return p

    def test_owned_matching_bytes_and_cleanup_survive(self):
        with tempfile.TemporaryDirectory() as folder:
            result=observations(self.fixture(folder))
            self.assertIs(result['data'].get('success'),True)
            self.assertEqual(result['cleanupDetails'].get('remaining'),0)
            self.assertIs(result['imagesAuthenticated'],True)
            self.assertEqual(result['errors'],[])

    def test_malformed_native_json_retains_failure_receipt(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);(p/'discovery.json').write_text('{broken')
            result=observations(p)
            self.assertIs(result['imagesAuthenticated'],False)
            self.assertTrue(any('discovery.json' in e for e in result['errors']))
            self.assertEqual(result['cleanupDetails'].get('remaining'),0)

    def test_malformed_cleanup_json_retains_native_evidence(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);(p/'cleanup.json').write_text('[]')
            result=observations(p)
            self.assertIs(result['data'].get('success'),True)
            self.assertTrue(any('cleanup.json' in e for e in result['errors']))

    def test_missing_referenced_frame_is_invalid_not_exception(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);(p/'frame.png').unlink()
            result=observations(p)
            self.assertIs(result['imagesAuthenticated'],False)
            self.assertTrue(any('frame.png' in e for e in result['errors']))

    def test_unowned_image_path_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder)
            (p/'discovery.json').write_text(json.dumps({'images':[{'file':'../frame.png','sha256':'anything'}]}))
            result=observations(p)
            self.assertIs(result['imagesAuthenticated'],False)
            self.assertTrue(result['errors'])

    def test_extension_image_is_authenticated_separately(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);data=json.loads((p/'discovery.json').read_text())
            (p/'options.png').write_bytes(b'')
            data['extensionImages']=[{'file':'options.png','sha256':data['images'][0]['sha256']}]
            (p/'discovery.json').write_text(json.dumps(data))
            result=observations(p)
            self.assertIs(result['extensionImagesAuthenticated'],True)
            self.assertEqual(len(result['data']['images']),1)
            self.assertEqual(result['errors'],[])

    def test_extension_missing_bytes_cannot_pass_baseline_authentication(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);data=json.loads((p/'discovery.json').read_text())
            data['extensionImages']=[{'file':'options.png','sha256':data['images'][0]['sha256']}]
            (p/'discovery.json').write_text(json.dumps(data))
            result=observations(p)
            self.assertIs(result['imagesAuthenticated'],True)
            self.assertIs(result['extensionImagesAuthenticated'],False)
            self.assertTrue(result['errors'])

    def test_extension_cannot_reuse_baseline_image(self):
        with tempfile.TemporaryDirectory() as folder:
            p=self.fixture(folder);data=json.loads((p/'discovery.json').read_text())
            data['extensionImages']=data['images']
            (p/'discovery.json').write_text(json.dumps(data))
            result=observations(p)
            self.assertIs(result['extensionImagesAuthenticated'],False)
            self.assertTrue(result['errors'])

    def test_cleanup_nonzero_remains_failure(self):
        result=run_cleanup([sys.executable,'-c','raise SystemExit(7)'],os.environ.copy(),2)
        self.assertEqual(result['exit'],7)
        self.assertTrue(result['errors'])

    def test_cleanup_timeout_retains_error_and_reaps_child(self):
        result=run_cleanup([sys.executable,'-c','import time; time.sleep(2)'],os.environ.copy(),0.05)
        self.assertIsNone(result['exit'])
        self.assertTrue(any('timeout' in e.lower() for e in result['errors']))

if __name__=='__main__':unittest.main()
