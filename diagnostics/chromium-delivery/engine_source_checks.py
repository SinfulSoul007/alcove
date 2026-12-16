"""Regression checks for the portable engine source verifier's input boundaries."""
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import urllib.request


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/check-engine-source.py'


class EngineSourceChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location('check_engine_source', SCRIPT)
        cls.verifier = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.verifier)

    def test_path_components_reject_traversal_and_ambiguous_forms(self):
        for value in ('../input', '/input', 'a/../input', 'a//input', 'a/./input', 'a\\input', 'a\0input'):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.verifier.path_parts(value)

    def test_read_excludes_symlinks_even_when_their_target_is_inside_root(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'real').mkdir()
            (root / 'real/input').write_bytes(b'abc')
            (root / 'link').symlink_to('real', target_is_directory=True)
            (root / 'real/alias').symlink_to('input')
            for value in ('link/input', 'real/alias'):
                with self.subTest(value=value), self.assertRaises((OSError, ValueError)):
                    self.verifier.read_bounded(root, value, 3)
            self.assertEqual(self.verifier.read_bounded(root, 'real/input', 3), b'abc')

    def test_source_bytes_require_size_git_blob_and_sha256(self):
        verifier = self.verifier
        item = {'size': 3, 'sha256': hashlib.sha256(b'abc').hexdigest(),
                'gitBlob': hashlib.sha1(b'blob 3\0abc').hexdigest()}
        verifier.authenticate_source('input', item, b'abc')
        for other in (b'ab', b'abcdef', b'abd'):
            with self.subTest(other=other), self.assertRaises(ValueError):
                verifier.authenticate_source('input', item, other)
        invalid_git = {**item, 'gitBlob': '0' * 40}
        with self.assertRaises(ValueError):
            verifier.authenticate_source('input', invalid_git, b'abc')

    def test_lock_rejects_redirectable_url_extra_source_and_bad_postimage_path(self):
        lock_path = ROOT / 'engine/alcove/source-lock.json'
        for mutate in (
            lambda lock: next(iter(lock['sources'].values())).update(source='https://example.test/input'),
            lambda lock: lock['sources'].update({'../input': next(iter(lock['sources'].values()))}),
            lambda lock: next(iter(lock['patches'].values()))['postimages'].update({'../input': '0' * 64}),
        ):
            lock = json.loads(lock_path.read_text())
            mutate(lock)
            with self.subTest(mutate=mutate), self.assertRaises(ValueError):
                self.verifier.validate_lock(lock)

    def test_fetch_bounds_the_body_and_requires_exact_canonical_response(self):
        url = 'https://raw.githubusercontent.com/ardia-browser/ardia/example/source'
        requests = []

        class Response(io.BytesIO):
            def __init__(self, body, status, response_url, headers):
                super().__init__(body)
                self.status, self.url, self.headers = status, response_url, headers
                self.requested = None

            def read(self, size):
                self.requested = size
                return super().read(size)

            def geturl(self):
                return self.url

        class Opener:
            def open(self, request, timeout):
                requests.append((request.get_method(), dict(request.header_items()), timeout))
                return answer

        verifier = self.verifier
        answer = Response(b'abc', 200, url, {'Content-Length': '3'})
        self.assertEqual(verifier.download(Opener(), {'source': url, 'size': 3}), b'abc')
        self.assertEqual(answer.requested, 4)
        self.assertEqual(requests[0][0], 'GET')
        self.assertTrue(all(key.lower() not in ('authorization', 'proxy-authorization', 'cookie') for key in requests[0][1]))
        for answer in (Response(b'abc', 301, url, {}), Response(b'abc', 200, url + '/new', {}),
                       Response(b'abc', 200, url, {'Content-Encoding': 'gzip'}),
                       Response(b'abc', 200, url, {'Content-Length': '8'}), Response(b'abcdef', 200, url, {})):
            with self.subTest(status=answer.status, endpoint=answer.url, headers=answer.headers), self.assertRaises(ValueError):
                verifier.download(Opener(), {'source': url, 'size': 3})

    def test_proxy_is_respected_without_user_info_and_redirects_are_refused(self):
        verifier = self.verifier
        proxy = {'https': 'http://localhost:9182', 'no': 'example.test'}
        with patch.object(urllib.request, 'getproxies', return_value=proxy):
            opener = verifier.make_anonymous_opener()
            handlers = [h for h in opener.handlers if isinstance(h, urllib.request.ProxyHandler)]
            self.assertEqual(handlers[0].proxies, proxy)
        with patch.object(urllib.request, 'getproxies', return_value={'all': proxy['https']}):
            opener = verifier.make_anonymous_opener()
            handlers = [h for h in opener.handlers if isinstance(h, urllib.request.ProxyHandler)]
            self.assertEqual(handlers[0].proxies['https'], proxy['https'])
        with patch.object(urllib.request, 'getproxies', return_value={'https': 'http://user:test@localhost:9182'}):
            with self.assertRaises(ValueError):
                verifier.make_anonymous_opener()
        original = urllib.request.Request('https://example.test/original')
        self.assertIsNone(verifier.RefuseRedirect().redirect_request(
            original, io.BytesIO(), 302, 'redirect', {'Location': 'https://example.test/redirected'},
            'https://example.test/redirected'))

    def test_identity_implementation_is_a_patch_output_and_never_a_fetch(self):
        lock = self.verifier.validate_lock(json.loads((ROOT / 'engine/alcove/source-lock.json').read_text()))
        self.assertEqual(len(lock['sources']), 19)
        self.assertNotIn(self.verifier.IDENTITY_SOURCE, lock['sources'])
        self.assertIn(self.verifier.IDENTITY_SOURCE, lock['patches'][self.verifier.IDENTITY_PATCH]['postimages'])

    def test_current_committed_preview_manifest_digest_detects_mutation(self):
        lock = self.verifier.validate_lock(json.loads((ROOT / 'engine/alcove/source-lock.json').read_text()))
        data = (ROOT / 'scripts/chromium-preview-inputs.json').read_bytes()
        self.assertEqual(len(self.verifier.preview_pins(data, lock)), 8)
        with self.assertRaises(ValueError):
            self.verifier.preview_pins(data + b' ', lock)


if __name__ == '__main__':
    unittest.main(verbosity=2)
