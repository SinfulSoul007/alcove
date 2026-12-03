import copy
import unittest
import tempfile
from pathlib import Path
import hashlib
from reference_blocking_fixture import qualify_phase, qualify_sequence, observe_fixture_file

NONCE='a1'*16

def evidence(phase):
    blocked=phase in ('filtered','reenabled','restarted')
    report=dict(nonce=NONCE,phase=phase,ready=True,allowedLoaded=True,allowedEvent='load',
        targetLoaded=not blocked,targetEvent='error' if blocked else 'load',
        cosmeticDisplay='none' if blocked else 'block',cosmeticVisibility='visible',cosmeticHeight=0 if blocked else 40)
    return dict(nonce=NONCE,phases={phase:dict(pageRequests=1,allowedRequests=1,targetRequests=0 if blocked else 1,reports=[report],reportSequence=1)})

class FilteringEvidence(unittest.TestCase):
    def test_malformed_fixture_retains_hash_and_failed_observation(self):
        with tempfile.TemporaryDirectory() as folder:
            p=Path(folder)/'state.json';raw=b'{broken';p.write_bytes(raw)
            result=observe_fixture_file(p)
            self.assertEqual(result['state'],{})
            self.assertEqual(result['sha256'],hashlib.sha256(raw).hexdigest())
            self.assertFalse(result['qualified']);self.assertTrue(result['errors'])
    def test_missing_fixture_is_failed_observation_not_exception(self):
        with tempfile.TemporaryDirectory() as folder:
            result=observe_fixture_file(Path(folder)/'missing.json')
            self.assertEqual(result['state'],{});self.assertIsNone(result['sha256'])
            self.assertFalse(result['qualified']);self.assertTrue(result['errors'])
    def test_baseline_resources_and_visible_element(self):
        self.assertTrue(qualify_phase(evidence('baseline'),'baseline'))
    def test_filtered_error_absence_and_cosmetic_hide(self):
        self.assertTrue(qualify_phase(evidence('filtered'),'filtered'))
    def test_canary_required_when_target_missing(self):
        s=evidence('filtered');s['phases']['filtered']['allowedRequests']=0
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_target_received_cannot_be_claimed_blocked(self):
        s=evidence('filtered');s['phases']['filtered']['targetRequests']=1
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_timeout_is_not_request_blocking(self):
        s=evidence('filtered');s['phases']['filtered']['reports'][0]['targetEvent']='timeout'
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_missing_cosmetic_effect_rejected(self):
        s=evidence('filtered');s['phases']['filtered']['reports'][0]['cosmeticHeight']=40
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_wrong_nonce_rejected(self):
        s=evidence('filtered');s['phases']['filtered']['reports'][0]['nonce']='b2'*16
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_disabled_requires_actual_restoration(self):
        s=evidence('disabled');s['phases']['disabled']['targetRequests']=0
        self.assertFalse(qualify_phase(s,'disabled'))
    def test_duplicate_reports_are_not_accepted(self):
        s=evidence('filtered');s['phases']['filtered']['reports']*=2
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_truthy_number_is_not_browser_boolean(self):
        s=evidence('filtered');s['phases']['filtered']['reports'][0]['allowedLoaded']=1
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_unknown_phase_rejected(self):
        self.assertFalse(qualify_phase(evidence('filtered'),'other'))
    def test_no_page_request_or_report_rejected(self):
        s=evidence('filtered');s['phases']['filtered']['pageRequests']=0
        self.assertFalse(qualify_phase(s,'filtered'))
    def test_nonfinite_cosmetic_measure_rejected(self):
        s=evidence('filtered');s['phases']['filtered']['reports'][0]['cosmeticHeight']=float('nan')
        self.assertFalse(qualify_phase(s,'filtered'))
    def sequence(self):
        s=dict(nonce=NONCE,phases={})
        for i,p in enumerate(('baseline','filtered','disabled','reenabled','restarted'),1):
            s['phases'][p]=evidence(p)['phases'][p];s['phases'][p]['reportSequence']=i
        return s
    def test_enable_disable_reenable_comparison(self):
        self.assertTrue(qualify_sequence(self.sequence()))
    def test_restarted_case_requires_network_and_cosmetic_filtering(self):
        self.assertTrue(qualify_phase(evidence('restarted'),'restarted'))
    def test_four_cases_do_not_qualify_cold_restart(self):
        s=self.sequence();del s['phases']['restarted']
        self.assertFalse(qualify_sequence(s))
    def test_restarted_target_request_rejects_blocking(self):
        s=self.sequence();s['phases']['restarted']['targetRequests']=1
        self.assertFalse(qualify_sequence(s))
    def test_restarted_report_must_follow_reenable(self):
        s=self.sequence();s['phases']['restarted']['reportSequence']=2
        self.assertFalse(qualify_sequence(s))
    def test_partial_sequence_cannot_qualify_original_blocking(self):
        s=self.sequence();del s['phases']['disabled']
        self.assertFalse(qualify_sequence(s))
    def test_out_of_order_controls_rejected(self):
        s=self.sequence();s['phases']['disabled']['reportSequence']=1
        self.assertFalse(qualify_sequence(s))

if __name__=='__main__':unittest.main()
