"""Offline checks of derived app input ordering and build identity."""
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / 'scripts/prepare-derived-chromium-preview.py'
SPEC = importlib.util.spec_from_file_location('derived_app_packaging', SCRIPT)
PACKAGER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGER)


class DerivedAppPackagingChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bundle = self.root / 'inputs'
        self.bundle.mkdir()
        self.output = self.root / 'output'
        self.manifest = self.root / 'approval.json'
        content = b'owned offline input'
        files = {}
        for name in PACKAGER.VERIFIER.FILE_LIMITS:
            path = self.bundle / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
            files[name] = {'bytes': len(content), 'sha256': hashlib.sha256(content).hexdigest()}
        self.approval = {
            'schemaVersion': 1,
            'provenance': {
                'sourceCommit': '1' * 40, 'derivedCommit': '2' * 40, 'engineKey': '3' * 40,
                'runID': 1, 'runAttempt': 2, 'artifactID': 3, 'artifactSHA256': '4' * 64,
            },
            'image': files[PACKAGER.VERIFIER.FRAMEWORK_ARCHIVE],
            'files': files,
        }
        data = json.dumps(self.approval).encode()
        self.manifest.write_bytes(data)
        self.digest = hashlib.sha256(data).hexdigest()

    def package(self, digest):
        return PACKAGER.package(self.bundle, self.manifest, digest, self.output,
                                self.root / 'unavailable-sdk', '5' * 40)

    def test_wrong_approval_digest_refuses_before_native_inspection_or_compile(self):
        with patch.object(PACKAGER.VERIFIER.PREVIEW, 'inspect', side_effect=AssertionError('native tool')), \
             patch.object(PACKAGER.subprocess, 'run', side_effect=AssertionError('process launched')):
            with self.assertRaisesRegex(ValueError, 'separately supplied digest'):
                self.package('0' * 64)
        self.assertFalse(self.output.exists())

    def test_changed_approved_header_refuses_before_native_inspection_or_compile(self):
        (self.bundle / PACKAGER.VERIFIER.C_HEADER).write_bytes(b'other offline input')
        with patch.object(PACKAGER.VERIFIER.PREVIEW, 'inspect', side_effect=AssertionError('native tool')), \
             patch.object(PACKAGER.subprocess, 'run', side_effect=AssertionError('process launched')):
            with self.assertRaisesRegex(ValueError, 'approved pin: ac_engine.h'):
                self.package(self.digest)
        self.assertFalse(self.output.exists())

    def test_derived_package_info_keeps_actual_source_and_has_independent_identity(self):
        info = PACKAGER.package_info({
            'AlcoveUpdateSigningPublicKey': 'retained key',
            'AlcoveUpdateProduct': 'dev.openbrowser.chromium-preview',
            'CFBundleExecutable': 'Alcove',
            'CFBundleIconFile': 'uncopied icon',
        }, self.approval['provenance']['derivedCommit'], '14.0')
        self.assertEqual(info['CFBundleIdentifier'], 'dev.openbrowser.chromium-derived-preview')
        self.assertEqual(info['CFBundleExecutable'], 'AlcoveChromiumDerived')
        self.assertEqual(info['AlcoveChromiumEngineSource'], '2' * 40)
        self.assertFalse(info['AlcovePreviewRuntimeQualified'])
        self.assertNotIn('AlcoveUpdateProduct', info)
        self.assertNotIn('AlcoveUpdateSigningPublicKey', info)

    def test_distribution_identity_is_product_specific_and_development_stays_disabled(self):
        base = plistlib.loads((PACKAGER.REPO / 'scripts/Info.plist').read_bytes())
        info = PACKAGER.package_info(base, '2' * 40, '14.0', include_release_identity=True)
        self.assertEqual(info['AlcoveUpdateProduct'], info['CFBundleIdentifier'])
        self.assertEqual(info['AlcoveUpdateSigningPublicKey'], base['AlcoveUpdateSigningPublicKey'])
        self.assertEqual(info['AlcoveReleaseTag'], base['AlcoveReleaseTag'].replace('-preview.', '-chromium-derived-preview.'))
        self.assertFalse(info['AlcovePreviewRuntimeQualified'])
        for bad in (dict(base, AlcoveReleaseTag='v1.0.0-preview.1'),
                    dict(base, AlcoveReleaseTag=base['AlcoveReleaseTag'].replace('-preview.', '-preview.extra.')),
                    dict(base, AlcoveUpdateSigningPublicKey='invalid'),
                    dict(base, CFBundleIdentifier='dev.openbrowser.chromium-preview')):
            with self.assertRaises(ValueError):
                PACKAGER.package_info(bad, '2' * 40, '14.0', include_release_identity=True)

    def test_compile_only_identity_does_not_require_a_publisher_key(self):
        base = plistlib.loads((PACKAGER.REPO / 'scripts/Info.plist').read_bytes())
        base.pop('AlcoveUpdateSigningPublicKey')
        info = PACKAGER.package_info(base, '2' * 40, '14.0', include_release_identity=True)
        self.assertEqual(info['AlcoveUpdateProduct'], 'dev.openbrowser.chromium-derived-preview')
        self.assertEqual(info['AlcoveReleaseTag'], base['AlcoveReleaseTag'].replace('-preview.', '-chromium-derived-preview.'))
        self.assertNotIn('AlcoveUpdateSigningPublicKey', info)
        self.assertFalse(info['AlcovePreviewRuntimeQualified'])

    def test_modules_copy_only_the_verified_headers_and_frozen_adapters(self):
        private = self.root / 'verified'
        private.mkdir()
        (private / PACKAGER.VERIFIER.C_HEADER).write_bytes(b'owned approved C header')
        (private / PACKAGER.VERIFIER.OBJC_HEADER).write_bytes(b'owned approved Objective-C header')
        source = self.root / 'source'
        adapters = source / 'vendor/ardia-engine-services'
        shutil.copytree(PACKAGER.REPO / 'vendor/ardia-engine-services', adapters)
        base_header = (adapters / 'ac_engine.h').read_bytes()
        build = self.root / 'build'
        build.mkdir()
        inputs = PACKAGER.stage_modules(SimpleNamespace(snapshot=private), source, build)
        self.assertEqual((build / 'ArdiaEngineServices/ac_engine.h').read_bytes(), b'owned approved C header')
        self.assertEqual((build / 'ArdiaCore/ArdiaCore.h').read_bytes(), b'owned approved Objective-C header')
        self.assertEqual((adapters / 'ac_engine.h').read_bytes(), base_header)
        self.assertEqual(inputs['ArdiaEngineServices/module.modulemap'],
                         hashlib.sha256((adapters / 'module.modulemap').read_bytes()).hexdigest())

    def test_browser_retains_source_and_licenses_without_private_compiler_receipts(self):
        source = self.root / 'source'
        (source / 'Sources/Browser/ReaderAssets').mkdir(parents=True)
        (source / 'Resources/WebsiteProtection').mkdir(parents=True)
        (source / 'LICENSE').write_bytes(b'license')
        private = b'{"workspace":"/Users/builder/internal-workspace"}'
        for name in ('local-provenance/compiled.json', PACKAGER.VERIFIER.PUBLISHER_RECEIPT):
            location = self.bundle / name
            location.parent.mkdir(exist_ok=True)
            location.write_bytes(private)
            self.approval['files'][name] = {'bytes': len(private), 'sha256': hashlib.sha256(private).hexdigest()}
        raw = json.dumps(self.approval).encode()
        browser = self.root / 'Alcove.app'
        (browser / 'Contents').mkdir(parents=True)
        PACKAGER.copy_resources(source, browser, SimpleNamespace(snapshot=self.bundle), self.approval, raw,
                                for_browser=True)
        engine = browser / 'Contents/Resources/DerivedEngineSource'
        manifest = json.loads((engine / 'sources.json').read_bytes())
        self.assertEqual(manifest['engineCommit'], self.approval['provenance']['derivedCommit'])
        for name in ('Ardia-LICENSE.txt', 'Ardia-NOTICE.txt', 'Chromium-LICENSE.txt',
                     'source/derived-ardia-source.tar.gz', 'source/source-lock.json',
                     'source/' + PACKAGER.VERIFIER.HOSTED.SOURCE_ARCHIVE):
            self.assertEqual(manifest['files'][name], self.approval['files'][name])
            self.assertEqual((engine / name).read_bytes(), (self.bundle / name).read_bytes())
        self.assertFalse((engine / 'local-provenance').exists())
        self.assertFalse((engine / PACKAGER.VERIFIER.PUBLISHER_RECEIPT).exists())
        self.assertFalse((engine / 'approved-inputs.json').exists())
        for file in browser.rglob('*'):
            if file.is_file():
                self.assertNotIn(b'/Users/builder/', file.read_bytes())

    def test_only_derived_owner_links_chromium_with_reviewed_private_module_paths(self):
        source = self.root / 'source'
        paths = ['Sources/BrowserCore/Core.swift', 'Sources/Browser/Page.swift',
                 'Sources/Browser/main.swift', 'Sources/ChromiumPreview/main.swift']
        for name in paths:
            target = source / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('// owned offline fixture')
        build = self.root / 'build'
        framework = self.root / 'Frameworks'
        entry = self.root / 'AlcoveChromiumDerived'
        core, owner = PACKAGER.swift_commands(source, build, framework, entry, self.root / 'sdk', '14.0')
        self.assertNotIn('ALCOVE_DERIVED_ENGINE_IDENTITY', core)
        self.assertIn('ALCOVE_DERIVED_ENGINE_IDENTITY', owner)
        self.assertIn(str(build / 'ArdiaCore'), owner)
        self.assertIn(str(build / 'ArdiaEngineServices'), owner)
        self.assertIn(str(source / 'Sources/ChromiumPreview/main.swift'), owner)
        self.assertNotIn(str(source / 'Sources/Browser/main.swift'), owner)
        self.assertEqual(owner[owner.index('-framework') + 1], 'Chromium Framework')
        self.assertEqual(owner[-1], str(entry))


if __name__ == '__main__':
    unittest.main(verbosity=2)
