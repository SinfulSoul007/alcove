"""Compile-only on the host; capture only on the qualified disposable CI Mac."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys
import time
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'sidebar-compositor-frame'))
from contract import runtime_allowed, classify, validate_images, select_sdk
from generate import generate, generate_compositor


def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compile-only',action='store_true')
    parser.add_argument('--driver',choices=['per-tick','compositor-frame'],required=True)
    parser.add_argument('--pattern',choices=['flat','pattern'],required=True)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--sdk')
    parser.add_argument('--opacity-style',choices=['fading','opaque'],default='fading')
    parser.add_argument('--placement-transaction',choices=['split','atomic'],default='split')
    parser.add_argument('--sample-child',action='store_true')
    parser.add_argument('--viewport-clip',choices=['view','layer-mask'],default='view')
    args=parser.parse_args()
    args.axis="coupled"
    args.native_checks=False
    source_root=Path(__file__).resolve().parents[2]
    # Check before making a bundle, signing anything, or launching native code.
    if not args.compile_only:
        if not runtime_allowed(os.environ,platform.system(),platform.machine(),int((platform.mac_ver()[0] or '0').split('.')[0]),
                               subprocess.check_output(['xcrun','--sdk','macosx','--show-sdk-version'],text=True).strip() if platform.system()=='Darwin' else ''):
            raise SystemExit('Refusing native execution outside the qualified disposable runner')
        xcode=subprocess.check_output(['xcodebuild','-version'],text=True)
        if not xcode.startswith('Xcode 26.5\n'): raise SystemExit('Refusing native execution without Xcode26.5')
    default_sdk=Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
    selected_sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
    sdk=select_sdk(args.compile_only,args.sdk,selected_sdk,str(default_sdk) if default_sdk.is_dir() else None)
    if not args.compile_only and Path(sdk).resolve()!=Path(selected_sdk).resolve():
        raise SystemExit('Refusing native execution with a different selected SDK')
    paths=[source_root/'diagnostics/sidebar-compositor-frame'/name for name in ['Checks.swift','Compositor.swift','TransitionState.swift','NativeChecks.swift','StateChecks.swift','check-state.sh','run.py','contract.py','test_contract.py']]
    paths += [source_root/'diagnostics/sidebar-display-clock'/name for name in ['DisplayClock.swift','CaptureRuntime.swift','contract.py','Checks.swift']]
    paths += [source_root/'.github/workflows/ci.yml',source_root/'.github/workflows/sidebar-compositor-frame.yml']
    paths += [source_root/'diagnostics/wk-frame-research'/name for name in ['WKCapture.swift','generate.py','run.py','RunLoopTrace.swift']]
    paths += [source_root/'diagnostics/wk-frame-research/left_boundary.py']
    source=subprocess.check_output(['git','rev-parse','HEAD'],cwd=source_root,text=True).strip()
    inputs={str(path.relative_to(source_root)):sha(path) for path in paths}
    committed=True
    for name,digest in inputs.items():
        result=subprocess.run(['git','show',f'{source}:{name}'],cwd=source_root,capture_output=True)
        if result.returncode or hashlib.sha256(result.stdout).hexdigest()!=digest:committed=False
    if not args.compile_only and not committed:raise SystemExit('Runtime inputs differ from the committed source')
    output=(args.output or source_root/'.build/wk-frame-research'/('native-checks' if args.native_checks else args.driver)/args.pattern).resolve()
    output.mkdir(parents=True,exist_ok=False)
    generated=output/'GeneratedChecks.swift'
    generated.write_text(generate((source_root/'diagnostics/sidebar-compositor-frame/Checks.swift').read_text()))
    generated_digest=sha(generated)
    generated_compositor=output/'GeneratedCompositor.swift'
    generated_compositor.write_text(generate_compositor(paths[1].read_text(),args.opacity_style,args.placement_transaction,args.viewport_clip))
    generated_compositor_digest=sha(generated_compositor)
    app=output/'WK Frame Research QA.app';mac=app/'Contents/MacOS';mac.mkdir(parents=True)
    info=app/'Contents/Info.plist'
    info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier='dev.alcove.qa.wk-frame-research',
        CFBundleExecutable='ClockMotion',CFBundleName='WK Frame Research QA',CFBundlePackageType='APPL',CFBundleVersion='1',
        NSPrincipalClass='NSApplication',NSHighResolutionCapable=True,LSMinimumSystemVersion='14.0')))
    command=['xcrun','swiftc','-parse-as-library','-O','-warnings-as-errors','-sdk',sdk,'-target','arm64-apple-macosx14.0',
             '-module-cache-path',str(output/'cache'),str(generated),str(source_root/'diagnostics/wk-frame-research/WKCapture.swift'),str(source_root/'diagnostics/wk-frame-research/RunLoopTrace.swift'),str(generated_compositor),str(paths[2]),str(source_root/'diagnostics/sidebar-display-clock/DisplayClock.swift'),str(source_root/'diagnostics/sidebar-display-clock/CaptureRuntime.swift'),'-o',str(mac/'ClockMotion')]
    with (output/'compile.log').open('w') as log:result=subprocess.run(command,cwd=source_root,stdout=log,stderr=subprocess.STDOUT,timeout=180)
    receipt=dict(source=source,inputsSHA256=inputs,inputsCommitted=committed,driver=args.driver,mode=args.axis,pattern=args.pattern,nativeChecks=args.native_checks,opacityStyle=args.opacity_style,placementTransaction=args.placement_transaction,viewportClip=args.viewport_clip,sampleChildRequested=args.sample_child,command=command,
                 sdk=sdk,generatedSourceSHA256=generated_digest,generatedCompositorSHA256=generated_compositor_digest,compilerExit=result.returncode,compileOnly=args.compile_only,hostGUIExecuted=False)
    if result.returncode:
        (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
        print((output/'compile.log').read_text());return result.returncode
    receipt.update(binarySHA256=sha(mac/'ClockMotion'),infoSHA256=sha(info))
    if args.compile_only:
        receipt.update(inputsUnchanged=all(sha(source_root/name)==digest for name,digest in inputs.items()),nativeExecuted=False)
        (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
        print(json.dumps({k:receipt[k] for k in ['source','driver','mode','compilerExit','inputsCommitted','inputsUnchanged','compileOnly','nativeExecuted']}));return 0
    # Recheck the actual host before the first executable mutation/launch.
    actual_sdk=subprocess.check_output(['xcrun','--sdk','macosx','--show-sdk-version'],text=True).strip()
    assert runtime_allowed(os.environ,platform.system(),platform.machine(),int(platform.mac_ver()[0].split('.')[0]),actual_sdk)
    subprocess.run(['codesign','--force','--sign','-',str(app)],check=True,capture_output=True)
    verification=subprocess.run(['codesign','--verify','--strict','--verbose=2',str(app)],capture_output=True,text=True)
    if verification.returncode:raise RuntimeError(verification.stdout+verification.stderr)
    signature=subprocess.run(['codesign','-d','--verbose=4',str(app)],capture_output=True,text=True,check=True)
    binary_before=sha(mac/'ClockMotion');info_before=sha(info)
    capture=output/'capture'
    env={**os.environ,'ALCOVE_MOTION_DRIVER':args.driver,'ALCOVE_MOTION_AXIS':args.axis,'ALCOVE_MOTION_MARKERS':'1',
         'ALCOVE_MOTION_GEOMETRY':'off','ALCOVE_MOTION_PATTERN':args.pattern,'ALCOVE_MOTION_OUTPUT':str(capture),'ALCOVE_CAPTURE_SDK':actual_sdk}
    timed_out=False
    sampling=dict(requested=args.sample_child,executed=False)
    sampler=None
    with (output/'native.log').open('w') as log, (output/'sample-tool.log').open('w') as sample_log:
        child=subprocess.Popen([str(mac/'ClockMotion')],env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
        if args.sample_child:
            # Only the exact fresh child created above; never a name or search.
            sample_command=['/usr/bin/sample',str(child.pid),'8','10','-mayDie','-file',str(output/'sample-stacks.log')]
            sampling.update(targetPID=child.pid,command=sample_command,startedAt=time.monotonic())
            try:
                sampler=subprocess.Popen(sample_command,stdout=sample_log,stderr=subprocess.STDOUT,start_new_session=True)
                sampling.update(executed=True,samplerPID=sampler.pid)
            except OSError as error:sampling.update(error=str(error))
        try:code=child.wait(timeout=90)
        except subprocess.TimeoutExpired:
            timed_out=True;child.terminate()
            try:code=child.wait(timeout=10)
            except subprocess.TimeoutExpired:child.kill();code=child.wait(timeout=10)
        if sampler is not None:
            try:sample_code=sampler.wait(timeout=12)
            except subprocess.TimeoutExpired:
                sampling['timedOut']=True;sampler.terminate()
                try:sample_code=sampler.wait(timeout=3)
                except subprocess.TimeoutExpired:sampler.kill();sample_code=sampler.wait(timeout=3)
            sampling.update(exit=sample_code,reaped=True,completedAt=time.monotonic())
    if (output/'sample-stacks.log').is_file():sampling['stacksSHA256']=sha(output/'sample-stacks.log')
    sampling['toolLogSHA256']=sha(output/'sample-tool.log')
    log=(output/'native.log').read_text(errors='replace');print(log)
    motion=json.loads((capture/'motion.json').read_text()) if (capture/'motion.json').is_file() else {}
    passes=len(re.findall(r'^PASS:',log,re.M));failures=re.findall(r'^FAIL:.*$',log,re.M)
    unchanged=all(sha(source_root/name)==digest for name,digest in inputs.items()) and sha(generated)==generated_digest and sha(generated_compositor)==generated_compositor_digest
    images_valid=validate_images(capture,motion)
    executables_unchanged=sha(mac/'ClockMotion')==binary_before and sha(info)==info_before
    provenance=(committed and unchanged and executables_unchanged and images_valid and motion.get('mode')==args.axis and motion.get('driver')==args.driver and motion.get('pattern')==args.pattern and motion.get('captureProvider')=='WKWebView.takeSnapshot' and
                motion.get('ownedProcessID')==child.pid and motion.get('contentScope')=='currentProcess')
    classification=classify(code,timed_out,passes,failures,motion,provenance)
    receipt.update(sampling=sampling,nativeExecuted=True,nativePID=child.pid,nativeExit=code,nativeReaped=True,timedOut=timed_out,
        inputsUnchanged=unchanged,executablesUnchanged=executables_unchanged,imagesAuthenticated=images_valid,checks=passes+len(failures),passes=passes,failures=failures,
        classification=classification,allPixelChecksPassed=classification=='aligned',productionQualified=False,
        binarySHA256=sha(mac/'ClockMotion'),infoSHA256=sha(info),signatureVerificationExit=verification.returncode,
        signatureInfo=signature.stdout+signature.stderr,images=motion.get('images',[]),runtime=dict(system=platform.system(),
        machine=platform.machine(),version=platform.mac_ver()[0],sdk=actual_sdk,xcode=xcode))
    (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print('SIDEBAR_FRAME',json.dumps({k:receipt[k] for k in ['driver','mode','classification','checks','passes','nativeExit','productionQualified']}))
    return 2 if classification=='invalid' else 0


if __name__=='__main__':sys.exit(main())
