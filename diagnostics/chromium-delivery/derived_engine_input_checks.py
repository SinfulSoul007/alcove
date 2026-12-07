"""Offline coverage for derived bundle approval and framework layout."""
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/verify-derived-chromium-inputs.py'
SPEC = importlib.util.spec_from_file_location('derived_input_check', SCRIPT)
VERIFIER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFIER)


def pin(data):
    return {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}


class DerivedInputChecks(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.bundle = self.root / 'bundle'
        self.bundle.mkdir()
        self.approval = self.root / 'approval.json'
        self.files = {name: pin(b'owned fixture') for name in VERIFIER.FILE_LIMITS}

    def manifest(self):
        document = {
            'schemaVersion': 1,
            'provenance': {
                'sourceCommit': '1' * 40, 'derivedCommit': '2' * 40, 'engineKey': '3' * 40,
                'runID': 1, 'runAttempt': 1, 'artifactID': 2, 'artifactSHA256': '4' * 64,
            },
            'image': pin(b'owned fixture image'),
            'files': self.files,
        }
        return document

    def test_manifest_needs_exact_separately_supplied_digest(self):
        data = json.dumps(self.manifest()).encode()
        self.approval.write_bytes(data)
        self.assertEqual(VERIFIER.read_approval(self.approval, pin(data)['sha256']), self.manifest())
        with self.assertRaisesRegex(ValueError, 'approval SHA-256'):
            VERIFIER.read_approval(self.approval, '0' * 64)
        self.approval.write_bytes(data.replace(b'"schemaVersion": 1', b'"schemaVersion": 1, "schemaVersion": 1'))
        with self.assertRaisesRegex(ValueError, 'Duplicate key'):
            VERIFIER.read_approval(self.approval, pin(self.approval.read_bytes())['sha256'])

    def test_manifest_refuses_mixed_unknown_or_oversized_inputs(self):
        for key, replacement in (('../extra', pin(b'x')), ('ac_engine.h', {'bytes': 9_000_000, 'sha256': '1' * 64})):
            with self.subTest(key=key):
                old = self.files.get(key)
                self.files[key] = replacement
                self.approval.write_text(json.dumps(self.manifest()))
                with self.assertRaises(ValueError):
                    VERIFIER.read_approval(self.approval, pin(self.approval.read_bytes())['sha256'])
                if old is None:
                    del self.files[key]
                else:
                    self.files[key] = old

    def test_private_copy_rejects_symlink_and_same_size_replacement(self):
        path = self.bundle / 'ac_engine.h'
        path.write_bytes(b'owned fixture')
        snapshot = self.root / 'snapshot'
        snapshot.mkdir()
        VERIFIER.copy_approved(self.bundle, snapshot, path.name, self.files[path.name])
        self.assertEqual((snapshot / path.name).read_bytes(), b'owned fixture')
        (snapshot / path.name).unlink()
        path.write_bytes(b'alter fixture')
        with self.assertRaisesRegex(ValueError, 'ac_engine.h'):
            VERIFIER.copy_approved(self.bundle, snapshot, path.name, self.files[path.name])
        path.unlink()
        actual = self.root / 'elsewhere.h'
        actual.write_bytes(b'owned fixture')
        path.symlink_to(actual)
        with self.assertRaises(OSError):
            VERIFIER.copy_approved(self.bundle, snapshot, path.name, self.files[path.name])

    def framework(self):
        root = self.root / VERIFIER.PREVIEW.FRAMEWORK
        version = root / 'Versions' / VERIFIER.HOSTED.CHROMIUM
        helpers = version / 'Helpers'
        helpers.mkdir(parents=True)
        image = version / 'Chromium Framework'
        image.write_bytes(b'owned fixture image')
        image.chmod(0o755)
        (root / 'Versions/Current').symlink_to(VERIFIER.HOSTED.CHROMIUM)
        (root / 'Chromium Framework').symlink_to('Versions/Current/Chromium Framework')
        for name in ('Helpers', 'Libraries', 'Resources'):
            (version / name).mkdir(exist_ok=True)
            (root / name).symlink_to('Versions/Current/' + name)
        for name in VERIFIER.PREVIEW.HELPERS:
            executable = name.removesuffix('.app')
            contents = helpers / name / 'Contents'
            binary = contents / 'MacOS' / executable
            binary.parent.mkdir(parents=True)
            binary.write_bytes(b'owned helper fixture')
            binary.chmod(0o755)
            (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': executable}))
        for tool in VERIFIER.PREVIEW.TOOLS:
            binary = helpers / tool
            binary.write_bytes(b'owned tool fixture')
            binary.chmod(0o755)
        return root, helpers, image

    def test_role_layout_rejects_unsafe_executable_or_missing_helper(self):
        root, helpers, image = self.framework()
        roles = VERIFIER.framework_roles(root)
        self.assertEqual(len(roles), 1 + len(VERIFIER.PREVIEW.HELPERS) + len(VERIFIER.PREVIEW.TOOLS))
        self.assertIn(image, roles)
        helper = helpers / next(iter(VERIFIER.PREVIEW.HELPERS)) / 'Contents/Info.plist'
        helper.write_bytes(plistlib.dumps({'CFBundleExecutable': '../../Chromium Framework'}))
        with self.assertRaisesRegex(ValueError, 'helper executable'):
            VERIFIER.framework_roles(root)
        (helpers / next(iter(VERIFIER.PREVIEW.TOOLS))).unlink()
        with self.assertRaisesRegex(ValueError, 'helper roles'):
            VERIFIER.framework_roles(root)

    def test_publisher_inventory_must_match_real_archive_inventory(self):
        root, _, image = self.framework()
        archive = self.root / 'framework.tar.xz'
        with tarfile.open(archive, 'w:xz', dereference=False) as stream:
            stream.add(root, arcname=root.name)
        pin_record = pin(archive.read_bytes())
        destination = self.root / 'archive-staging'
        typed = VERIFIER.PREVIEW.stage_framework(
            archive, destination, pin=(pin_record['bytes'], pin_record['sha256']))
        published = VERIFIER.published_inventory(typed)
        VERIFIER.check_inventory(typed, published)
        relative = image.relative_to(root).as_posix()
        published[relative] = pin(b'wrong binary')
        with self.assertRaisesRegex(ValueError, 'publisher inventory'):
            VERIFIER.check_inventory(typed, published)

    def test_archive_limits_reject_noncanonical_links_before_extraction(self):
        archive = self.root / 'unsafe.tar.xz'
        with tarfile.open(archive, 'w:xz') as stream:
            member = tarfile.TarInfo(VERIFIER.PREVIEW.FRAMEWORK + '/test')
            member.type = tarfile.SYMTYPE
            member.linkname = '../elsewhere'
            stream.addfile(member)
        with self.assertRaises(ValueError):
            VERIFIER.check_archive_limits(archive)

    def test_full_offline_verification_binds_success_receipt_and_source_archive(self):
        root, _, image = self.framework()
        archive = self.bundle / VERIFIER.FRAMEWORK_ARCHIVE
        with tarfile.open(archive, 'w:xz', dereference=False) as stream:
            stream.add(root, arcname=root.name)
        manifest = self.manifest()
        manifest['image'] = pin(image.read_bytes())
        stock_source = 'source/' + VERIFIER.HOSTED.SOURCE_ARCHIVE
        publisher = VERIFIER.PUBLISHER_RECEIPT
        derived_archive = 'source/derived-ardia-source.tar.gz'
        pack = ROOT / 'engine/alcove'
        lock = json.loads((pack / 'source-lock.json').read_bytes())
        data = {name: b'owned fixture' for name in VERIFIER.FILE_LIMITS
                if name not in (VERIFIER.FRAMEWORK_ARCHIVE, publisher, derived_archive)}
        data[VERIFIER.OBJC_HEADER] = b'owned Objective-C header fixture'
        data[VERIFIER.C_HEADER] = b'owned additive C header fixture'
        data[VERIFIER.FRAMEWORK_INVENTORY] = json.dumps(
            VERIFIER.published_inventory(VERIFIER.PREVIEW.inventory(root))).encode()
        for name in lock['patches']:
            data['source/' + name] = (pack / 'patches' / name).read_bytes()
        identity = lock['patches'][VERIFIER.SOURCE.IDENTITY_PATCH]['postimages']
        identity[VERIFIER.SOURCE.PUBLIC_HEADER] = pin(data[VERIFIER.C_HEADER])['sha256']
        data[VERIFIER.SOURCE_LOCK] = json.dumps(lock).encode()
        fixture_repo = self.root / 'fixture-repo'
        local_lock = fixture_repo / 'engine/alcove/source-lock.json'
        local_lock.parent.mkdir(parents=True)
        local_lock.write_bytes(data[VERIFIER.SOURCE_LOCK])
        for name, content in data.items():
            path = self.bundle / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        source_members = {
            'engine/ardiacore/src/ardia/core/public/ArdiaCore.h': data[VERIFIER.OBJC_HEADER],
            VERIFIER.SOURCE.PUBLIC_HEADER: data[VERIFIER.C_HEADER],
            'LICENSE': data['Ardia-LICENSE.txt'],
            'NOTICE': data['Ardia-NOTICE.txt'],
        }
        pins = {name: (len(content), pin(content)['sha256']) for name, content in (
            (VERIFIER.PREVIEW.HEADER_INPUT, data[VERIFIER.OBJC_HEADER]),
            (VERIFIER.HOSTED.SOURCE_ARCHIVE, data[stock_source]),
        )}
        for name in VERIFIER.PREVIEW.POLICY_INPUTS:
            content = b'owned ' + name.encode()
            source_members['packages/ardiacore/scripts/signing/' + name] = content
            pins['references/launch-policy/' + name] = (len(content), pin(content)['sha256'])
        with tarfile.open(self.bundle / derived_archive, 'w:gz', format=tarfile.PAX_FORMAT,
                          pax_headers={'comment': manifest['provenance']['derivedCommit']}) as archive:
            for name, content in source_members.items():
                member = tarfile.TarInfo('derived-ardia-source/' + name)
                member.size = len(content)
                archive.addfile(member, io.BytesIO(content))
        files = manifest['files']
        files.update({name: pin((self.bundle / name).read_bytes()) for name in files if name != publisher})
        postimages = {}
        for patch_record in lock['patches'].values():
            postimages.update(patch_record['postimages'])
        receipt = {
            'schema': 1, 'phase': 'full', 'status': 'linked-and-packaged',
            'source': manifest['provenance']['sourceCommit'],
            'runtime': {'actions': 'true', 'event': 'workflow_dispatch', 'runner': 'github-hosted',
                        'system': 'Darwin', 'architecture': 'arm64', 'macOS': '26.7.2',
                        'sdk': '26.5', 'xcode': 'Xcode 26.5'},
            'checkouts': {'ardia': {'commit': VERIFIER.HOSTED.ARDIA_COMMIT},
                          'chromium': {'commit': VERIFIER.HOSTED.CHROMIUM_COMMIT}},
            'derivedSource': {'commit': manifest['provenance']['derivedCommit'],
                              'engineKey': manifest['provenance']['engineKey'], 'baseEngineKey': '0' * 40,
                              'patchPostimages': postimages,
                              'sourceLockSHA256': files[VERIFIER.SOURCE_LOCK]['sha256']},
            'publishedSources': {name: record for name, record in files.items() if name.startswith('source/')},
            'publishedArchive': {'file': VERIFIER.FRAMEWORK_ARCHIVE, **files[VERIFIER.FRAMEWORK_ARCHIVE],
                                 'matchingHeaders': {name: files[name]['sha256']
                                                     for name in (VERIFIER.OBJC_HEADER, VERIFIER.C_HEADER)}},
            'image': {'architecture': 'arm64', **manifest['image']},
        }

        def verify_fixture():
            raw = json.dumps(receipt).encode()
            (self.bundle / publisher).write_bytes(raw)
            files[publisher] = pin(raw)
            with patch.object(VERIFIER, 'REPO', fixture_repo), patch.dict(VERIFIER.PREVIEW.INPUTS, pins):
                return VERIFIER.verify(self.bundle, manifest, inspect_macho=False)

        report = verify_fixture()
        self.assertEqual(report['machoInspection'], 'not-requested')
        self.assertFalse(report['runtimeQualified'])
        receipt['publishedArchive']['matchingHeaders'][VERIFIER.C_HEADER] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'archive or headers'):
            verify_fixture()
        receipt['publishedArchive']['matchingHeaders'][VERIFIER.C_HEADER] = files[VERIFIER.C_HEADER]['sha256']
        receipt['status'] = 'failed'
        with self.assertRaisesRegex(ValueError, 'successful hosted build'):
            verify_fixture()

    def test_exact_symbol_validation_rejects_partial_export_match(self):
        # The host uses these concrete services, rather than ac_engine_call.
        # Keep this fixture independent of the validator's required-symbol set.
        host_exports = {
            '_ArdiaCoreMain', '_OBJC_CLASS_$_ArdiaCoreEngine',
            '_OBJC_CLASS_$_ArdiaCoreTab', '_OBJC_CLASS_$_ArdiaCoreWindow',
            '_ac_engine_read_identity_v1', '_ac_engine_set_event_sink',
            '_ac_downloads_list', '_ac_downloads_command',
            '_ac_extensions_list', '_ac_extensions_set_enabled', '_ac_extensions_configure',
            '_ac_extensions_reload', '_ac_extensions_uninstall',
            '_ac_extensions_install', '_ac_extensions_install_crx',
        }
        output = '\n'.join(f'        0x00005178  {name}' for name in sorted(host_exports))
        try:
            VERIFIER.check_exports(output)
        except ValueError as error:
            self.fail(f'The concrete host service closure must be accepted: {error}')
        for export in ('_ac_engine_read_identity_v1', '_OBJC_CLASS_$_ArdiaCoreTab',
                       '_OBJC_CLASS_$_ArdiaCoreWindow'):
            with self.subTest(export=export):
                with self.assertRaises(ValueError) as invalid:
                    VERIFIER.check_exports(output.replace(export, export + '_placeholder'))
                self.assertIn(export, str(invalid.exception))


if __name__ == '__main__':
    unittest.main(verbosity=2)
