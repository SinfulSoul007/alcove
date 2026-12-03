from pathlib import Path
import tempfile
import unittest
from reference_original_provenance import observe_original
EMPTY='e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
class OriginalProvenanceChecks(unittest.TestCase):
    def fixture(self,folder):
        root=Path(folder);stage=root/'stage';stage.mkdir();(stage/'member').write_bytes(b'');archive=root/'package.zip';archive.write_bytes(b'')
        return stage,archive
    def test_unchanged_package_is_preserved(self):
        with tempfile.TemporaryDirectory() as f:
            stage,archive=self.fixture(f);self.assertTrue(observe_original(stage,{'member':EMPTY},archive,EMPTY)['unchanged'])
    def test_changed_zip_is_rejected_even_when_members_match(self):
        with tempfile.TemporaryDirectory() as f:
            stage,archive=self.fixture(f);archive.write_bytes(b'changed');self.assertFalse(observe_original(stage,{'member':EMPTY},archive,EMPTY)['unchanged'])
    def test_missing_zip_is_rejected_without_aborting_receipt(self):
        with tempfile.TemporaryDirectory() as f:
            stage,archive=self.fixture(f);archive.unlink();r=observe_original(stage,{'member':EMPTY},archive,EMPTY);self.assertFalse(r['unchanged']);self.assertIsNone(r['archiveAfterSHA256'])
    def test_changed_member_is_rejected(self):
        with tempfile.TemporaryDirectory() as f:
            stage,archive=self.fixture(f);(stage/'member').write_bytes(b'changed');self.assertFalse(observe_original(stage,{'member':EMPTY},archive,EMPTY)['unchanged'])
if __name__=='__main__':unittest.main()
