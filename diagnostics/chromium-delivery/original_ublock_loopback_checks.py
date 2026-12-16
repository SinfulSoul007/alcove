"""Check the loopback response contract without starting a listener."""
import importlib.util
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

STIMULUS = Path(__file__).resolve().parents[1] / 'original-ublock-native/loopback_ublock.py'
SPEC = importlib.util.spec_from_file_location('original_ublock_stimulus', STIMULUS)
LOOPBACK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LOOPBACK)


class LoopbackChecks(unittest.TestCase):
    def setUp(self):
        self.traffic = LOOPBACK.Traffic()
        self.token = 'ab' * 16
        self.query = '?token=' + self.token

    def test_page_uses_the_reviewed_filter_and_a_separate_same_origin_control(self):
        status, kind, page = self.traffic.route(LOOPBACK.PAGE + self.query)
        self.assertEqual((status, kind), (200, 'text/html; charset=utf-8'))
        self.assertIn(f'"{LOOPBACK.AD_SCRIPT}"'.encode(), page)
        self.assertIn(f'"{LOOPBACK.CONTROL_SCRIPT}"'.encode(), page)
        self.assertIn(self.token.encode(), page)
        for outcome in ('loaded', 'error', 'wrong-script', 'timeout'):
            self.assertIn(outcome.encode(), page)
        self.assertNotIn(b'http://', page)
        self.assertNotIn(b'https://', page)

    def test_routes_record_exact_observed_requests_without_inventing_blocking(self):
        self.traffic.route(LOOPBACK.PAGE + self.query)
        status, kind, control = self.traffic.route(LOOPBACK.CONTROL_SCRIPT + self.query)
        self.assertEqual((status, kind), (200, 'text/javascript; charset=utf-8'))
        self.assertIn(self.token.encode(), control)
        proof = json.loads(self.traffic.route(LOOPBACK.PROOF + self.query)[2])
        self.assertEqual(proof, {'token': self.token, 'page': 1, 'control': 1, 'ad': 0})
        status, _, ad = self.traffic.route(LOOPBACK.AD_SCRIPT + self.query)
        self.assertEqual(status, 200)
        self.assertIn(self.token.encode(), ad)
        self.assertNotEqual(ad, control)
        self.assertEqual(json.loads(self.traffic.route(LOOPBACK.PROOF + self.query)[2])['ad'], 1)

    def test_exported_counts_are_detached_from_later_requests(self):
        self.traffic.route(LOOPBACK.PAGE + self.query)
        partial = self.traffic.snapshot()
        self.traffic.route(LOOPBACK.CONTROL_SCRIPT + self.query)
        self.assertEqual(partial, {self.token: {'page': 1, 'control': 0, 'ad': 0}})
        self.assertEqual(self.traffic.snapshot(), {self.token: {'page': 1, 'control': 1, 'ad': 0}})

    def test_interrupted_server_exports_partial_counts_and_announced_origin(self):
        self.traffic.route(LOOPBACK.PAGE + self.query)
        listener = MagicMock()
        listener.__enter__.return_value = listener
        listener.server_port = 41231
        listener.handle_request.side_effect = KeyboardInterrupt
        stdout = io.StringIO()
        with tempfile.TemporaryDirectory() as directory:
            records = Path(directory) / 'loopback-requests.json'
            with patch.object(LOOPBACK, 'ThreadingHTTPServer', return_value=listener) as open_listener, \
                 patch.object(LOOPBACK, 'Traffic', return_value=self.traffic), redirect_stdout(stdout), \
                 patch.object(sys, 'argv', ['loopback_ublock.py', '--records', str(records)]):
                LOOPBACK.main()
            open_listener.assert_called_once()
            self.assertEqual(open_listener.call_args.args[0], ('127.0.0.1', 0))
            self.assertEqual(json.loads(stdout.getvalue()), {'origin': 'http://127.0.0.1:41231'})
            self.assertEqual(json.loads(records.read_bytes()), {
                'origin': 'http://127.0.0.1:41231',
                'requests': {self.token: {'page': 1, 'control': 0, 'ad': 0}},
            })

    def test_unowned_tokens_and_invalid_queries_do_not_contaminate_counts(self):
        other = '?token=' + 'cd' * 16
        self.assertEqual(self.traffic.route(LOOPBACK.AD_SCRIPT + other)[0], 404)
        self.assertEqual(self.traffic.route('/unknown' + self.query)[0], 404)
        self.assertEqual(self.traffic.route('//[malformed' + self.query)[0], 404)
        self.assertEqual(self.traffic.route(LOOPBACK.PAGE + '?token=foo')[0], 404)
        self.assertEqual(self.traffic.route(LOOPBACK.PAGE + self.query + '&token=foo')[0], 404)
        self.traffic.route(LOOPBACK.PAGE + self.query)
        self.assertEqual(json.loads(self.traffic.route(LOOPBACK.PROOF + self.query)[2])['ad'], 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
