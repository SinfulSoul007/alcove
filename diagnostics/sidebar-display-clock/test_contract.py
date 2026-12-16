import copy
import os
from pathlib import Path
import tempfile
import unittest
from contract import runtime_allowed, classify_measurement, validate_images


class ContractTests(unittest.TestCase):
    def setUp(self):
        self.environment = dict(GITHUB_ACTIONS='true', RUNNER_ENVIRONMENT='github-hosted', RUNNER_OS='macOS')
        self.motion = dict(checks=39, failures=0, driver='display-clock', mode='coupled',
                           curve='linear', duration=.28, driverUpdates={'hiding':8,'showing':9},
                           driverCompletions={'hiding':'display-link','showing':'display-link'},
                           driverElapsed={'hiding':.285,'showing':.29},
                           allRecordedFramesRetained=True, retainedStreamFrames=1,
                           ownedProcessID=123, ownedWindowID=456, contentScope='currentProcess',
                           permissionsRequested=False, screenRecordingStateUnchanged=True)

    def test_qualified_disposable_runtime_is_admitted(self):
        self.assertTrue(runtime_allowed(self.environment,'Darwin','arm64',26,'26.5'))

    def test_host_self_hosted_and_changed_runtime_are_rejected(self):
        for env,system,machine,major,sdk in [({},'Darwin','arm64',26,'26.5'),
                ({**self.environment,'RUNNER_ENVIRONMENT':'self-hosted'},'Darwin','arm64',26,'26.5'),
                ({**self.environment,'GITHUB_ACTIONS':'1'},'Darwin','arm64',26,'26.5'),
                ({**self.environment,'RUNNER_OS':'Linux'},'Darwin','arm64',26,'26.5'),
                (self.environment,'Linux','arm64',26,'26.5'),(self.environment,'Darwin','x86_64',26,'26.5'),
                (self.environment,'Darwin','arm64',15,'26.5'),(self.environment,'Darwin','arm64',26,'27.0')]:
            with self.subTest(env=env,system=system,machine=machine,major=major,sdk=sdk):
                self.assertFalse(runtime_allowed(env,system,machine,major,sdk))

    def test_complete_alignment_has_distinct_verdict(self):
        self.assertEqual(classify_measurement(0,False,39,[],self.motion,True),'aligned')

    def test_completed_document_pixel_failure_is_not_a_setup_failure_or_repair(self):
        failures=['FAIL: hiding keeps actual right-anchored document pixels aligned with the page boundary']
        self.motion['failures']=1
        self.assertEqual(classify_measurement(1,False,38,failures,self.motion,True),'pixel-red')

    def test_incomplete_or_inconsistent_measurement_is_invalid(self):
        for code,timed,passes,failures,motion,provenance in [
                (0,True,39,[],self.motion,True),(2,False,39,[],self.motion,True),
                (0,False,38,[],self.motion,True),(0,False,39,[],self.motion,False),
                (0,False,39,[],{**self.motion,'checks':37},True),
                (0,False,39,[],{**self.motion,'failures':1},True),
                (0,False,39,[],{**self.motion,'allRecordedFramesRetained':False},True),
                (0,False,39,[],{**self.motion,'curve':'spring'},True),
                (0,False,39,[],{**self.motion,'duration':.5},True),
                (0,False,39,[],{**self.motion,'driver':'transaction'},True),
                (0,False,39,[],{**self.motion,'driverUpdates':{'hiding':0,'showing':9}},True),
                (0,False,39,[],{**self.motion,'permissionsRequested':True},True),
                (0,False,39,[],{**self.motion,'screenRecordingStateUnchanged':False},True)]:
            with self.subTest(code=code,timed=timed,passes=passes,motion=motion):
                self.assertEqual(classify_measurement(code,timed,passes,failures,motion,provenance),'invalid')

    def test_nonpixel_or_baseline_failure_is_invalid(self):
        for failure in ['FAIL: hiding retains the original live document and unsaved draft',
                        'FAIL: pinned-start keeps actual right-anchored document pixels aligned with the page boundary',
                        'FAIL: showing selected driver supplies multiple actual updates']:
            with self.subTest(failure=failure):
                self.assertEqual(classify_measurement(1,False,38,[failure],{**self.motion,'failures':1},True),'invalid')

    def image_manifest(self,root):
        import hashlib
        data=b'original retained pixel file';digest=hashlib.sha256(data).hexdigest()
        images=[];frames=[]
        for index,phase in enumerate(['pinned-start','hiding','showing']):
            name=f'{index:03d}-{phase}.png';(root/name).write_bytes(data)
            images.append(dict(file=name,sha256=digest,phase=phase,presentationTime=float(index)))
            frames.append(dict(phase=phase,presentationTime=float(index),pageEdge=8))
        (root/'post-stream-restored.png').write_bytes(data)
        images.append(dict(file='post-stream-restored.png',sha256=digest,phase='post-stream-restored',presentationTime=4.0))
        return {**self.motion,'images':images,'frames':frames,'retainedStreamFrames':3}

    def test_image_manifest_requires_copied_bytes_count_and_local_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);motion=self.image_manifest(root)
            self.assertTrue(validate_images(root,motion))
            for change in ['count','not-copied','traversal','digest','missing']:
                changed=copy.deepcopy(motion)
                if change=='count':changed['retainedStreamFrames']=4
                elif change=='not-copied':changed['allRecordedFramesRetained']=False
                elif change=='traversal':changed['images'][0]['file']='../000-pinned-start.png'
                elif change=='digest':changed['images'][0]['sha256']='0'*64
                else:changed['images'][0]['file']='missing.png'
                with self.subTest(change=change):self.assertFalse(validate_images(root,changed))

    def test_fallback_or_late_completion_cannot_qualify_the_display_clock(self):
        for key,value in [('driverCompletions',{'hiding':'fallback','showing':'display-link'}),
                          ('driverCompletions',{}),('driverElapsed',{'hiding':.53,'showing':.29}),
                          ('driverElapsed',{'hiding':.1,'showing':.29})]:
            with self.subTest(key=key,value=value):
                self.assertEqual(classify_measurement(0,False,39,[],{**self.motion,key:value},True),'invalid')
        control={**self.motion,'driver':'per-tick','driverCompletions':{'hiding':'per-tick','showing':'per-tick'}}
        self.assertEqual(classify_measurement(0,False,39,[],control,True),'aligned')

    def test_still_only_or_missing_inventory_frame_cannot_count_as_complete(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);motion=self.image_manifest(root)
            for change in ['still-only','dropped','wrong-time','wrong-phase','missing-phase','duplicate']:
                changed=copy.deepcopy(motion)
                if change=='still-only':changed['images']=changed['images'][-1:];changed['retainedStreamFrames']=0;changed['frames']=[]
                elif change=='dropped':changed['images'].pop(1);changed['retainedStreamFrames']=2
                elif change=='wrong-time':changed['images'][1]['presentationTime']=99.0
                elif change=='wrong-phase':changed['images'][1]['phase']='showing'
                elif change=='missing-phase':
                    changed['images'].pop(1);changed['frames'].pop(1);changed['retainedStreamFrames']=2
                else:changed['images'][1]=changed['images'][0]
                with self.subTest(change=change):self.assertFalse(validate_images(root,changed))

    def test_wrapper_refuses_host_before_creating_or_signing_an_app(self):
        import subprocess
        with tempfile.TemporaryDirectory() as temp:
            output=Path(temp)/'must-not-exist'
            env=dict(os.environ);env.pop('GITHUB_ACTIONS',None)
            result=subprocess.run(['python3',str(Path(__file__).with_name('run.py')),'--driver','display-clock',
                                   '--axis','coupled','--output',str(output)],env=env,capture_output=True,text=True)
            self.assertNotEqual(result.returncode,0)
            self.assertIn('Refusing native execution',result.stdout+result.stderr)
            self.assertFalse(output.exists())


if __name__=='__main__': unittest.main()
