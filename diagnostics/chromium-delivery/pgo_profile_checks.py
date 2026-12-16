"""Exercise the actual sync PGO gate with an offline hook-output fixture."""
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock


DRIVER = Path(__file__).resolve().parents[2] / 'scripts/build-hosted-derived-engine.py'
SPEC = importlib.util.spec_from_file_location('derived_engine', DRIVER)
ENGINE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ENGINE)

DECODED = b'owned decoded PGO profile fixture\n' * 1024
STORED = gzip.compress(DECODED, mtime=0)


def injected_hashes(data):
    return {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}


class PGOProfileChecks(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        evidence = root/'evidence'
        evidence.mkdir()
        self.builder = ENGINE.Builder(root/'work',evidence,'full')
        pgo_directory = self.builder.src/'chrome/build/pgo_profiles'
        pgo_directory.mkdir(parents=True)
        self.marker = pgo_directory.parent/'mac-arm.pgo.txt'
        self.marker.write_text(ENGINE.PGO+'\n')
        self.profile = pgo_directory/ENGINE.PGO
        self.receipt = evidence/'build.json'
        clang = self.builder.src/'third_party/llvm-build/Release+Asserts/bin/clang'
        clang.parent.mkdir(parents=True)
        clang.write_bytes(b'no executable is invoked by this offline test')
        self.builder.check_chromium_source = lambda: None
        # The sync path reads fixture artifacts, with all external commands intercepted.
        self.builder.quick = self.tool_output
        self.builder.run = self.hook_output
        stored_md5 = hashlib.md5(STORED,usedforsecurity=False).hexdigest()
        self.pins = mock.patch.multiple(
            ENGINE,
            PGO_STORED_BYTES=len(STORED), PGO_STORED_MD5=stored_md5,
            PGO_STORED_SHA256=injected_hashes(STORED)['sha256'],
            PGO_DECODED_BYTES=len(DECODED), PGO_DECODED_SHA256=injected_hashes(DECODED)['sha256'],
        )
        self.pins.start()
        self.addCleanup(self.pins.stop)

    @staticmethod
    def tool_output(*args, **kwargs):
        if args[-1]=='HEAD':
            return ENGINE.DEPOT_COMMIT
        if args[-1]=='HEAD^{tree}':
            return ENGINE.DEPOT_TREE
        if args[-1]=='--untracked-files=no':
            return ''
        if args[-1]=='--version':
            return 'offline clang fixture'
        raise AssertionError(f'Unexpected external tool use: {args}')

    @staticmethod
    def hook_output(name,args,**kwargs):
        if name=='01-resolve-actual-dependencies':
            Path(args[-1]).write_text('{"solutions":{}}\n')
        elif name=='01-query-installed-cipd':
            package = 'build/siso/mac-arm64'
            Path(args[-1]).write_text(json.dumps({'result':{'src/third_party/siso/cipd':[
                {'package':package,'pin':{'package':package,'instance_id':ENGINE.SISO_INSTANCE}},
            ]}}))
        elif name not in ('01-sync-dependencies','01-run-hooks'):
            raise AssertionError(f'Unexpected external stage use: {name}')

    def proof(self):
        return json.loads(self.receipt.read_text()).get('armPGO')

    def run_profile(self):
        try:
            self.builder.sync()
        except ENGINE.BuildError as error:
            return str(error)
        return None

    def test_generational_gzip_object_decodes_into_accepted_compiler_input(self):
        self.assertNotEqual(len(STORED),len(DECODED))
        self.profile.write_bytes(gzip.decompress(STORED))
        self.assertIsNone(self.run_profile())
        proof = self.proof()
        self.assertEqual(proof['publisherObjectReference']['generation'],ENGINE.PGO_GENERATION)
        self.assertEqual(proof['publisherObjectReference']['storedEncoding'], 'gzip')
        self.assertEqual(proof['publisherObjectReference']['storedBytes'], len(STORED))
        self.assertEqual(proof['publisherObjectReference']['storedMD5'], ENGINE.PGO_STORED_MD5)
        self.assertEqual(proof['publisherObjectReference']['storedSHA256'], injected_hashes(STORED)['sha256'])
        self.assertFalse(proof['publisherObjectReference']['verifiedInThisRun'])
        self.assertEqual(proof['decodedCompilerInput']['expected'],injected_hashes(DECODED))
        self.assertEqual(proof['decodedCompilerInput']['observed'],injected_hashes(DECODED))

    def test_transport_bytes_wrong_length_and_same_size_changes_stay_red(self):
        for candidate in (STORED, DECODED[:-1], b'x'+DECODED[1:]):
            with self.subTest(bytes=len(candidate), prefix=candidate[:1]):
                self.profile.write_bytes(candidate)
                self.assertIn('decoded compiler input',self.run_profile() or '')
                receipt = self.proof()
                self.assertEqual(receipt['decodedCompilerInput']['expected'],injected_hashes(DECODED))
                self.assertEqual(receipt['decodedCompilerInput']['observed'],injected_hashes(candidate))

    def test_missing_file_or_changed_marker_is_recorded_before_rejection(self):
        self.assertIn('decoded compiler input',self.run_profile() or '')
        self.assertIsNone(self.proof()['decodedCompilerInput']['observed'])
        self.profile.write_bytes(DECODED)
        self.marker.write_text('other.profdata\n')
        self.assertIn('marker differs',self.run_profile() or '')
        proof = self.proof()
        self.assertEqual(proof['marker'],{'expected':ENGINE.PGO,'observed':'other.profdata'})
        self.assertEqual(proof['decodedCompilerInput']['observed'],injected_hashes(DECODED))


if __name__=='__main__':
    unittest.main(verbosity=2)

