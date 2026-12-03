from pathlib import Path
import hashlib
import tempfile
import unittest
from reference_provenance import snapshot

class ProvenanceChecks(unittest.TestCase):
    def test_unchanged_files_remain_qualified(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'owner';path.write_bytes(b'known signed bytes')
            expected = hashlib.sha256(b'known signed bytes').hexdigest()
            self.assertIs(snapshot({str(path):expected},path,expected).get('inputsUnchanged'),True)

    def test_relocated_owner_preserves_an_invalid_receipt_instead_of_throwing(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'Netnyahoo';path.write_bytes(b'known signed bytes')
            expected = hashlib.sha256(b'known signed bytes').hexdigest()
            path.rename(Path(folder)/'Ardia')
            result = snapshot({},path,expected)
            self.assertIs(result.get('inputsUnchanged'),False)
            self.assertIn('ownerAfterSHA256',result)
            self.assertIsNone(result['ownerAfterSHA256'])

    def test_changed_or_missing_source_is_not_qualified(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'source';path.write_bytes(b'changed')
            self.assertIs(snapshot({str(path):'wrong'},path,'wrong').get('inputsUnchanged'),False)
            path.unlink()
            self.assertIs(snapshot({str(path):'wrong'},path,'wrong').get('inputsUnchanged'),False)

if __name__=='__main__':unittest.main()
