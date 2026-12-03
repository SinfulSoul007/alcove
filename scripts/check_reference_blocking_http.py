import contextlib
import http.client
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
from reference_blocking_fixture import create_server, qualify_phase
from check_reference_blocking_fixture import NONCE, evidence

class FixtureWire(unittest.TestCase):
    @contextlib.contextmanager
    def running(self):
        with tempfile.TemporaryDirectory() as d:
            state=Path(d)/'state.json';server=create_server(state,NONCE)
            thread=threading.Thread(target=lambda:server.serve_forever(poll_interval=.02),daemon=True);thread.start()
            try:yield server,state
            finally:server.shutdown();thread.join(2);server.server_close()
    def request(self,server,path,method='GET',body=None,headers=None):
        conn=http.client.HTTPConnection('127.0.0.1',server.server_port,timeout=2)
        try:
            conn.request(method,path,body=body,headers=headers or {});r=conn.getresponse();return r.status,dict(r.headers),r.read()
        finally:conn.close()
    def test_loopback_binding_has_no_reverse_dns_dependency(self):
        with patch('socket.getfqdn',side_effect=AssertionError('loopback must not reverse-resolve')):
            with self.running() as (s,p):
                self.assertEqual(s.server_name,'127.0.0.1')
                self.assertEqual(self.request(s,f'/resource/{NONCE}/filtered/target.js')[0],200)
    def test_target_always_served_even_in_filtered_phase(self):
        with self.running() as (s,p):
            status,headers,body=self.request(s,f'/resource/{NONCE}/filtered/target.js')
            self.assertEqual(status,200);self.assertIn(b'window.__alcoveTarget=',body)
            self.assertEqual(headers['Cache-Control'],'no-store')
    def test_owned_page_contains_cosmetic_marker_and_self_resources(self):
        with self.running() as (s,p):
            status,headers,body=self.request(s,f'/case/{NONCE}/baseline')
            self.assertEqual(status,200);self.assertIn(f'data-alcove-filter="{NONCE}"'.encode(),body)
            self.assertIn(b'getComputedStyle',body);self.assertIn("connect-src 'self'",headers['Content-Security-Policy'])
            state=json.loads(p.read_text());self.assertEqual(state['phases']['baseline']['pageRequests'],1)
            self.assertFalse(qualify_phase(state,'baseline'))
    def test_wrong_nonce_and_unknown_phase_are_not_resources(self):
        with self.running() as (s,p):
            self.assertEqual(self.request(s,f'/resource/{"b2"*16}/filtered/target.js')[0],404)
            self.assertEqual(self.request(s,f'/resource/{NONCE}/other/target.js')[0],404)
    def test_foreign_host_is_rejected(self):
        with self.running() as (s,p):self.assertEqual(self.request(s,f'/case/{NONCE}/baseline',headers={'Host':'elsewhere.invalid'})[0],421)
    def report(self,s,phase,body,origin=True):
        base=f'http://127.0.0.1:{s.server_port}'
        headers={'Content-Type':'application/json','Origin':base if origin else 'https://elsewhere.invalid','Referer':f'{base}/case/{NONCE}/{phase}'}
        return self.request(s,f'/report/{NONCE}/{phase}','POST',json.dumps(body).encode(),headers)
    def test_report_records_server_counters_and_rejects_duplicate(self):
        with self.running() as (s,p):
            for path in (f'/case/{NONCE}/baseline',f'/resource/{NONCE}/baseline/allowed.js',f'/resource/{NONCE}/baseline/target.js'):
                self.assertEqual(self.request(s,path)[0],200)
            report=evidence('baseline')['phases']['baseline']['reports'][0]
            self.assertEqual(self.report(s,'baseline',report)[0],200)
            state=json.loads(p.read_text());self.assertTrue(qualify_phase(state,'baseline'))
            self.assertEqual(self.report(s,'baseline',report)[0],409)
            self.assertEqual(len(json.loads(p.read_text())['phases']['baseline']['reports']),1)
    def test_foreign_origin_and_counter_injection_rejected(self):
        with self.running() as (s,p):
            report=evidence('baseline')['phases']['baseline']['reports'][0]
            self.assertEqual(self.report(s,'baseline',report,origin=False)[0],403)
            report['targetRequests']=0
            self.assertEqual(self.report(s,'baseline',report)[0],400)
    def test_state_is_not_a_web_route(self):
        with self.running() as (s,p):self.assertEqual(self.request(s,'/state.json')[0],404)

if __name__=='__main__':unittest.main()
