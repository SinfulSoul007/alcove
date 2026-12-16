"""Exercise pinned input downloads with a local HTTP server, without engine use."""
import hashlib
import http.server
import importlib.util
import contextlib
import io
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / 'scripts/fetch-chromium-preview-inputs.py'


class FetchChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not SCRIPT.is_file():
            raise AssertionError('Public pinned Chromium input bootstrap is not implemented')
        spec = importlib.util.spec_from_file_location('preview_fetch', SCRIPT)
        cls.fetcher = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.fetcher)

    def response(self, body):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(body)
            def log_message(self, *_):
                pass
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return 'http://127.0.0.1:' + str(server.server_port) + '/input'

    def record(self, url, data=b'original'):
        return dict(path='references/input', url=url, bytes=len(data), sha256=hashlib.sha256(data).hexdigest())

    def test_complete_download_is_authenticated_and_valid_cache_needs_no_network(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            record = self.record(self.response(b'original'))
            self.fetcher.fetch_one(record, root)
            target = root / 'references/input'
            self.assertTrue(target.is_file(), 'Authenticated input was not published')
            self.assertEqual(target.read_bytes(), b'original')
            identity = target.stat().st_ino
            record['url'] = 'http://127.0.0.1:1/unavailable'
            self.fetcher.fetch_one(record, root)
            self.assertEqual(target.stat().st_ino, identity)

    def test_bad_hash_short_response_and_overflow_never_publish_partial_input(self):
        for response in [b'modified', b'short', b'original-more']:
            with self.subTest(response=response), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                record = self.record(self.response(response))
                with self.assertRaises(ValueError):
                    self.fetcher.fetch_one(record, root)
                self.assertEqual(list(root.rglob('*')), [root / 'references'])

    def test_existing_corrupt_input_is_left_untouched(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'references').mkdir()
            target = root / 'references/input'
            target.write_bytes(b'modified')
            with self.assertRaises(ValueError):
                self.fetcher.fetch_one(self.record('http://127.0.0.1:1/unavailable'), root)
            self.assertEqual(target.read_bytes(), b'modified')

    def test_manifest_matches_all_builder_pins_and_uses_public_immutable_sources(self):
        records = self.fetcher.load_manifest()
        self.assertEqual(len(records), 8)
        self.assertTrue(all(record['url'].startswith(('https://github.com/ardia-browser/ardia/releases/download/engine-659b17962c65/',
                          'https://raw.githubusercontent.com/ardia-browser/ardia/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/')) for record in records))

    def receipt_preserves_link_target(self, symbolic):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            cache = root / 'cache'; (cache / 'references').mkdir(parents=True)
            (cache / 'references/input').write_bytes(b'original')
            victim = root / 'unrelated'; victim.write_bytes(b'preserve-other-file')
            receipt = cache / 'public-input-receipt.json'
            if symbolic: receipt.symlink_to(victim)
            else: os.link(victim, receipt)
            record = self.record('http://127.0.0.1:1/unavailable')
            with patch.object(self.fetcher, 'load_manifest', return_value=[record]), \
                 patch('sys.argv', [str(SCRIPT), '--destination', str(cache)]), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.fetcher.main()
            self.assertEqual(victim.read_bytes(), b'preserve-other-file', 'Receipt publication truncated an unrelated link target')
            self.assertFalse(receipt.is_symlink())
            self.assertNotEqual(receipt.stat().st_ino, victim.stat().st_ino)

    def test_receipt_publication_does_not_follow_existing_symlink(self):
        self.receipt_preserves_link_target(True)

    def test_receipt_publication_does_not_truncate_existing_hardlink(self):
        self.receipt_preserves_link_target(False)


if __name__ == '__main__':
    unittest.main(verbosity=2)
