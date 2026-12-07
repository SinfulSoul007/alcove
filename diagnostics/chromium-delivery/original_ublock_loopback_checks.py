"""Check the loopback response contract without starting a listener."""
import importlib.util
import json
from pathlib import Path
import unittest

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
