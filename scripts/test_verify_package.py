"""Preview version invariants; native executable/signature checks live separately."""
from copy import deepcopy
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]

class DeliveredVersionTests(unittest.TestCase):
    def verify(self, change=None):
        info = plistlib.loads((ROOT / 'scripts/Info.plist').read_bytes())
        if change:
            change(info)
        with tempfile.TemporaryDirectory(prefix='alcove-version-verifier-') as directory:
            package = Path(directory) / 'preview.zip'
            with zipfile.ZipFile(package, 'w', compression=zipfile.ZIP_DEFLATED) as z:
                z.writestr('Alcove.app/Contents/Info.plist', plistlib.dumps(info))
                for name in ['LICENSE.PhishDestroy.txt', 'domains.txt', 'source.json']:
                    z.write(ROOT / 'Resources/WebsiteProtection' / name,
                            'Alcove.app/Contents/Resources/WebsiteProtection/' + name)
                z.writestr('Alcove.app/Contents/Resources/Alcove.icns', b'structure fixture')
                z.writestr('Alcove.app/Contents/Resources/LICENSE.txt', b'structure fixture')
                # This verifier checks structure/metadata. The real pipeline
                # separately verifies Mach-O slices and strict code signatures.
                executable = zipfile.ZipInfo('Alcove.app/Contents/MacOS/' + info['CFBundleExecutable'])
                executable.external_attr = 0o100755 << 16
                z.writestr(executable, b'not executed: metadata fixture')
            return subprocess.run([sys.executable, str(ROOT / 'scripts/verify-package.py'), str(package)],
                                  cwd=ROOT, capture_output=True, text=True)

    def test_current_repository_metadata_is_accepted(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_previous_release_tag_is_rejected(self):
        def change(info):
            info['AlcoveReleaseTag'] = 'v999.0.0-preview.1'
        self.assertNotEqual(self.verify(change).returncode, 0, 'A different updater version was accepted')

    def test_missing_release_tag_is_rejected(self):
        self.assertNotEqual(self.verify(lambda info: info.pop('AlcoveReleaseTag', None)).returncode, 0)

    def test_malformed_release_tag_is_rejected(self):
        self.assertNotEqual(self.verify(lambda info: info.update(AlcoveReleaseTag='not-a-version')).returncode, 0)

    def test_noncanonical_preview_number_is_rejected(self):
        def change(info):
            info['AlcoveReleaseTag'] = 'v' + info['CFBundleShortVersionString'] + '-preview.01'
        self.assertNotEqual(self.verify(change).returncode, 0)

    def test_noncanonical_version_is_rejected_even_when_tag_matches_it(self):
        def change(info):
            info['CFBundleShortVersionString'] = '01.2.3'
            info['AlcoveReleaseTag'] = 'v01.2.3-preview.1'
        self.assertNotEqual(self.verify(change).returncode, 0)

if __name__ == '__main__':
    unittest.main()
