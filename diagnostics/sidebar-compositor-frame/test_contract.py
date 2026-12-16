import copy
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contract import classify

class ContractChecks(unittest.TestCase):
    def setUp(self):
        self.motion = dict(checks=41, failures=0, driver='compositor-frame', mode='coupled', curve='linear', duration=.28,
            driverUpdates={'hiding':8,'showing':8}, driverCompletions={'hiding':'display-link','showing':'display-link'},
            driverElapsed={'hiding':.29,'showing':.29}, preparationMs={'hiding':20,'showing':30},
            liveSizeChanges={'hiding':1,'showing':1}, physicalRequests={'hiding':1,'showing':1},
            fallbacks={'hiding':False,'showing':False}, pattern='flat',
            allRecordedFramesRetained=True, permissionsRequested=False, screenRecordingStateUnchanged=True,
            warmup=dict(applicable=True,valid=True,milliseconds=123.0,imageRetained=False))
    def verdict(self,motion=None,failures=None,code=0,proof=True):
        failures=failures or []
        return classify(code,False,41-len(failures),failures,motion or self.motion,proof)
    def test_complete_measured_animation_is_distinct_from_pixel_red(self):
        self.assertEqual(self.verdict(),'aligned')
        failure=['FAIL: hiding keeps actual right-anchored document pixels aligned with the page boundary']
        self.assertEqual(self.verdict({**self.motion,'failures':1},failure,1),'pixel-red')
    def test_fallback_and_expired_preparation_never_qualify(self):
        for key,value in [('preparationMs',{'hiding':50,'showing':1}),('preparationMs',{'hiding':float('nan'),'showing':1}),
                ('preparationMs',{'hiding':-1,'showing':1}),('fallbacks',{'hiding':True,'showing':False}),
                ('physicalRequests',{'hiding':2,'showing':1}),('liveSizeChanges',{'hiding':2,'showing':1}),
                ('driverCompletions',{'hiding':'fallback','showing':'display-link'}),
                ('driverElapsed',{'hiding':.6,'showing':.29}),('driverUpdates',{'hiding':0,'showing':8})]:
            with self.subTest(key=key,value=value):self.assertEqual(self.verdict({**self.motion,key:value}),'invalid')
    def test_missing_or_corrupted_provenance_and_document_failure_are_invalid(self):
        self.assertEqual(self.verdict(proof=False),'invalid')
        for key in self.motion:
            changed=copy.deepcopy(self.motion);del changed[key]
            with self.subTest(key=key):self.assertEqual(self.verdict(changed),'invalid')
        f=['FAIL: hiding retains the original live document and unsaved draft']
        self.assertEqual(self.verdict({**self.motion,'failures':1},f,1),'invalid')
    def test_malformed_maps_and_boolean_counts_cannot_qualify(self):
        for key in ['driverUpdates','driverElapsed','driverCompletions','preparationMs','physicalRequests','liveSizeChanges','fallbacks']:
            for value in [None,[],True]:
                with self.subTest(key=key,value=value):self.assertEqual(self.verdict({**self.motion,key:value}),'invalid')
        for key in ['physicalRequests','liveSizeChanges']:
            with self.subTest(key=key):self.assertEqual(self.verdict({**self.motion,key:{'hiding':True,'showing':1}}),'invalid')
    def test_per_tick_control_retains_original_39_check_contract(self):
        control={**self.motion,'driver':'per-tick','checks':39,
            'driverCompletions':{'hiding':'per-tick','showing':'per-tick'}}
        self.assertEqual(classify(0,False,39,[],control,True),'aligned')
    def test_cold_failed_or_retained_warmup_cannot_qualify_candidate(self):
        missing=copy.deepcopy(self.motion);missing.pop('warmup')
        self.assertEqual(self.verdict(missing),'invalid')
        for warmup in [None,{},dict(applicable=False,valid=True,milliseconds=1,imageRetained=False),
                dict(applicable=True,valid=False,milliseconds=1,imageRetained=False),
                dict(applicable=True,valid=True,milliseconds=float('nan'),imageRetained=False),
                dict(applicable=True,valid=True,milliseconds=-1,imageRetained=False),
                dict(applicable=True,valid=True,milliseconds=True,imageRetained=False),
                dict(applicable=True,valid=True,milliseconds=1,imageRetained=True)]:
            with self.subTest(warmup=warmup):self.assertEqual(self.verdict({**self.motion,'warmup':warmup}),'invalid')
    def test_runtime_uses_selected_xcode_sdk_while_host_compile_can_pin_clt(self):
        from contract import select_sdk
        self.assertEqual(select_sdk(False,None,'/Xcode/SDK26.5','/CLT/SDK26.5'),'/Xcode/SDK26.5')
        self.assertEqual(select_sdk(True,None,'/Xcode/SDK26.5','/CLT/SDK26.5'),'/CLT/SDK26.5')
        self.assertEqual(select_sdk(True,None,'/Xcode/SDK26.5',None),'/Xcode/SDK26.5')
        self.assertEqual(select_sdk(False,'/explicit','/Xcode/SDK26.5','/CLT/SDK26.5'),'/explicit')
    def test_wrapper_refuses_host_before_creating_any_output(self):
        import os
        env=dict(os.environ);env.pop('GITHUB_ACTIONS',None)
        with tempfile.TemporaryDirectory() as temp:
            target=Path(temp)/'forbidden'
            result=subprocess.run([sys.executable,str(Path(__file__).with_name('run.py')),
                '--driver','compositor-frame','--pattern','flat','--output',str(target)],env=env,capture_output=True,text=True)
            self.assertNotEqual(result.returncode,0)
            self.assertIn('Refusing native execution',result.stdout+result.stderr)
            self.assertFalse(target.exists())

if __name__=='__main__':unittest.main()
