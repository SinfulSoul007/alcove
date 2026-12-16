"""Filesystem-only checks for preview input authentication and extraction."""
import hashlib
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
import sys
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / 'scripts/prepare-chromium-preview.py'


class PreviewChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not SCRIPT.is_file():
            raise AssertionError('Chromium preview builder is not implemented')
        spec = importlib.util.spec_from_file_location('chromium_preview', SCRIPT)
        cls.builder = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.builder)

    def archive(self, directory, entries):
        path = directory / 'framework.tar.xz'
        with tarfile.open(path, 'w:xz') as output:
            for name, kind, value, mode in entries:
                member = tarfile.TarInfo(name)
                member.mode = mode
                if kind == 'directory':
                    member.type = tarfile.DIRTYPE
                    output.addfile(member)
                elif kind == 'link':
                    member.type = tarfile.SYMTYPE
                    member.linkname = value
                    output.addfile(member)
                else:
                    member.size = len(value)
                    output.addfile(member, io.BytesIO(value))
        return path

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS has per-symlink modes')
    def test_staging_restores_link_mode_independently_of_target_and_umask(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            probe = root / 'probe'
            probe.symlink_to('missing')
            link_mode = 0o700 if probe.lstat().st_mode & 0o777 != 0o700 else 0o755
            archive = self.archive(root, [
                ('Chromium Framework.framework', 'directory', None, 0o700),
                ('Chromium Framework.framework/native', 'file', b'engine', 0o600),
                ('Chromium Framework.framework/alias', 'link', 'native', link_mode),
            ])
            self.builder.stage_framework(archive, root / 'stage')
            alias = root / 'stage/Chromium Framework.framework/alias'
            self.assertEqual(alias.lstat().st_mode & 0o777, link_mode)
            self.assertEqual(alias.stat().st_mode & 0o777, 0o600)

    def test_valid_framework_preserves_bytes_modes_and_internal_links(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            link_mode = 0o755 if sys.platform == 'darwin' else 0o777
            archive = self.archive(root, [
                ('Chromium Framework.framework', 'directory', None, 0o755),
                ('Chromium Framework.framework/Versions', 'directory', None, 0o755),
                ('Chromium Framework.framework/Versions/1', 'directory', None, 0o755),
                ('Chromium Framework.framework/Versions/1/Chromium Framework', 'file', b'original-engine', 0o755),
                ('Chromium Framework.framework/Versions/Current', 'link', '1', link_mode),
                ('Chromium Framework.framework/Chromium Framework', 'link', 'Versions/Current/Chromium Framework', link_mode),
            ])
            expected = self.builder.archive_inventory(archive)
            destination = root / 'Frameworks'
            self.builder.stage_framework(archive, destination, expected)
            framework = destination / 'Chromium Framework.framework'
            self.assertEqual((framework / 'Chromium Framework').read_bytes(), b'original-engine')
            self.assertEqual((framework / 'Versions/Current').readlink(), Path('1'))
            self.assertEqual((framework / 'Versions/1/Chromium Framework').stat().st_mode & 0o777, 0o755)
            self.assertEqual(self.builder.inventory(framework), expected)

    def test_unsafe_archive_never_creates_destination(self):
        cases = [
            [('Chromium Framework.framework/../../escape', 'file', b'bad', 0o644)],
            [('/absolute', 'file', b'bad', 0o644)],
            [('Other.framework/file', 'file', b'bad', 0o644)],
            [('Chromium Framework.framework/link', 'link', '../../escape', 0o755)],
            [('Chromium Framework.framework/link', 'link', '/tmp', 0o755)],
            [('Chromium Framework.framework/link', 'link', 'target', 0o755),
             ('Chromium Framework.framework/link/file', 'file', b'bad', 0o644)],
            [('Chromium Framework.framework/file', 'file', b'one', 0o644),
             ('Chromium Framework.framework/file', 'file', b'two', 0o644)],
        ]
        for entries in cases:
            with self.subTest(entries=entries), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                archive = self.archive(root, entries)
                destination = root / 'Frameworks'
                with self.assertRaises(ValueError):
                    expected = self.builder.archive_inventory(archive)
                    self.builder.stage_framework(archive, destination, expected)
                self.assertFalse(destination.exists())

    def test_staging_refuses_existing_destination_without_changing_it(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            archive = self.archive(root, [('Chromium Framework.framework/file', 'file', b'engine', 0o644)])
            destination = root / 'Frameworks'
            destination.mkdir()
            (destination / 'keep').write_bytes(b'untouched')
            with self.assertRaises(ValueError):
                self.builder.stage_framework(archive, destination, self.builder.archive_inventory(archive))
            self.assertEqual((destination / 'keep').read_bytes(), b'untouched')
            self.assertEqual(list(destination.iterdir()), [destination / 'keep'])

    def test_changed_input_is_rejected_even_when_size_matches(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'header'
            path.write_bytes(b'original')
            pinned = hashlib.sha256(b'original').hexdigest()
            self.builder.authenticate(path, 8, pinned)
            path.write_bytes(b'modified')
            with self.assertRaises(ValueError):
                self.builder.authenticate(path, 8, pinned)

    def test_changed_compiler_or_role_input_is_refused_before_native_build(self):
        targets = (
            'references/ArdiaCore.h',
            'references/launch-policy/gpu.entitlements',
            'references/launch-policy/renderer.entitlements',
        )
        for target in targets:
            with self.subTest(target=target), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                cache, output, sdk = root / 'cache', root / 'output', root / 'sdk'
                sdk.mkdir()
                pins = {}
                original = b'original fixture bytes'
                replacement = b'replaced fixture bytes'
                self.assertEqual(len(original), len(replacement))
                for name in self.builder.INPUTS:
                    path = cache / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(original)
                    pins[name] = (len(original), hashlib.sha256(original).hexdigest())

                entry = root / 'Sources/ChromiumPreview/main.swift'
                entry.parent.mkdir(parents=True)
                entry.write_bytes(b'fixture Swift entry')
                service = root / 'vendor/ardia-engine-services/ac_engine.h'
                service.parent.mkdir(parents=True)
                service.write_bytes(b'fixture service header')
                tool = root / 'scripts/prepare-chromium-preview.py'
                tool.parent.mkdir()
                tool.write_bytes(b'fixture script identity')

                authenticate = self.builder.authenticate
                final_shared_input = cache / next(reversed(pins))
                def replace_after_preflight(path, size, expected):
                    authenticate(path, size, expected)
                    if path == final_shared_input:
                        changed = (cache / target).with_suffix('.changed')
                        changed.write_bytes(replacement)
                        changed.replace(cache / target)

                with (patch.object(self.builder, '__file__', str(tool)),
                      patch.object(self.builder, 'INPUTS', pins),
                      patch.object(self.builder, 'SERVICE_HEADER_SHA256', hashlib.sha256(service.read_bytes()).hexdigest()),
                      patch.object(self.builder, 'authenticate', side_effect=replace_after_preflight),
                      patch.object(self.builder, 'stage_framework', side_effect=AssertionError('unsafe input reached framework staging')) as stage,
                      patch.object(self.builder.subprocess, 'run', side_effect=AssertionError('native command reached')),
                      patch.object(sys, 'argv', [str(tool), '--engine-inputs', str(cache), '--output', str(output),
                                                 '--sdk', str(sdk)])):
                    with self.assertRaisesRegex(ValueError, Path(target).name):
                        self.builder.main()
                    stage.assert_not_called()
                self.assertFalse(output.exists())

    def test_replacing_shared_archive_after_validation_cannot_escape_destination(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'original').mkdir(); (root / 'replacement').mkdir()
            archive = self.archive(root / 'original', [
                ('Chromium Framework.framework', 'directory', None, 0o755),
                ('Chromium Framework.framework/file', 'file', b'original', 0o644),
            ])
            replacement = self.archive(root / 'replacement', [('Chromium Framework.framework/../../escaped', 'file', b'escaped', 0o644)])
            expected = self.builder.archive_inventory(archive)
            validate = self.builder.archive_inventory
            def replace_after_validation(source):
                result = validate(source)
                replacement.replace(archive)
                return result
            with patch.object(self.builder, 'archive_inventory', replace_after_validation):
                try:
                    self.builder.stage_framework(archive, root / 'Frameworks', expected)
                except ValueError:
                    pass
            self.assertFalse((root / 'escaped').exists(), 'A changed cache archive wrote outside the framework destination')
            self.assertEqual((root / 'Frameworks/Chromium Framework.framework/file').read_bytes(), b'original',
                             'Extraction did not retain its authenticated private snapshot')


if __name__ == '__main__':
    unittest.main(verbosity=2)
