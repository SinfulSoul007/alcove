"""Throwaway same-viewport research. Host compilation only; actual CI runtime guard."""
import argparse
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('original_capture_contract',ROOT/'diagnostics/sidebar-display-clock/contract.py')
contract=importlib.util.module_from_spec(spec);spec.loader.exec_module(contract)
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def command(*args):return subprocess.check_output(args,text=True).strip()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compile-only',action='store_true')
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    if not args.compile_only:
        sdk_version=command('xcrun','--sdk','macosx','--show-sdk-version') if platform.system()=='Darwin' else ''
        if not contract.runtime_allowed(os.environ,platform.system(),platform.machine(),int((platform.mac_ver()[0] or '0').split('.')[0]),sdk_version):
            raise SystemExit('Refusing native execution outside the qualified disposable runner')
        xcode=command('xcodebuild','-version')
        if not xcode.startswith('Xcode 26.5\n'):raise SystemExit('Refusing native execution without selected Xcode26.5')
    selected=Path(command('xcrun','--show-sdk-path'))
    pinned=Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
    sdk=pinned if args.compile_only and pinned.is_dir() else selected
    names=['diagnostics/stable-capture-api/Probe.swift','diagnostics/stable-capture-api/run.py',
           'diagnostics/sidebar-compositor-frame/TransitionState.swift','diagnostics/sidebar-compositor-frame/Compositor.swift',
           'diagnostics/sidebar-display-clock/CaptureRuntime.swift','diagnostics/sidebar-display-clock/contract.py','.github/workflows/ci.yml']
    source=command('git','-C',str(ROOT),'rev-parse','HEAD')
    inputs={name:sha(ROOT/name) for name in names}
    committed=all(hashlib.sha256(subprocess.check_output(['git','show',source+':'+name],cwd=ROOT)).hexdigest()==digest for name,digest in inputs.items()) if not args.compile_only else False
    if not args.compile_only and not committed:raise SystemExit('Runtime inputs differ from committed source')
    output=args.output.resolve();output.mkdir(parents=True,exist_ok=False)
    app=output/'Capture API Comparison.app';binary=app/'Contents/MacOS/CaptureComparison';binary.parent.mkdir(parents=True)
    info=app/'Contents/Info.plist';info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier='dev.alcove.qa.capture-api-comparison',
        CFBundleExecutable=binary.name,CFBundleName='Capture API Comparison',CFBundlePackageType='APPL',CFBundleVersion='1',
        NSPrincipalClass='NSApplication',NSHighResolutionCapable=True,LSMinimumSystemVersion='14.0')))
    compile_command=['xcrun','swiftc','-parse-as-library','-O','-warnings-as-errors','-sdk',str(sdk),'-target','arm64-apple-macosx14.0',
        '-module-cache-path',str(output/'cache'),*[str(ROOT/name) for name in [names[0],names[2],names[3],names[4]]],'-o',str(binary)]
    with (output/'compile.log').open('w') as log:built=subprocess.run(compile_command,stdout=log,stderr=subprocess.STDOUT,timeout=180)
    receipt=dict(source=source,inputsSHA256=inputs,inputsCommitted=committed,compilerExit=built.returncode,command=compile_command,
        compileOnly=args.compile_only,nativeExecuted=False,hostGUIExecuted=False,productionQualified=False)
    if built.returncode:
        (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n');print((output/'compile.log').read_text());return built.returncode
    if args.compile_only:
        receipt.update(binarySHA256=sha(binary),infoSHA256=sha(info),inputsUnchanged=all(sha(ROOT/n)==d for n,d in inputs.items()))
        (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n');print(json.dumps(receipt));return 0
    subprocess.run(['codesign','--force','--sign','-',str(app)],check=True,capture_output=True)
    subprocess.run(['codesign','--verify','--strict',str(app)],check=True,capture_output=True)
    before_binary,before_info=sha(binary),sha(info)
    env={**os.environ,'ALCOVE_CAPTURE_COMPARISON_OUTPUT':str(output/'capture')}
    timed_out=False
    with (output/'native.log').open('w') as log:
        child=subprocess.Popen([str(binary)],env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
        try:code=child.wait(timeout=60)
        except subprocess.TimeoutExpired:
            timed_out=True;child.terminate()
            try:code=child.wait(timeout=5)
            except subprocess.TimeoutExpired:child.kill();code=child.wait(timeout=5)
    observations=output/'capture/observations.json'
    rows=json.loads(observations.read_text()) if observations.is_file() else []
    expected={'own0','wk0','wk1','own1','own2','wk2','wk3','own3','own4','wk4','wk5','own5'}
    valid=(not timed_out and code==0 and len(rows)==12 and {r.get('phase') for r in rows}==expected and
        all(r.get('valid') is True and r.get('permissionUnchanged') is True and r.get('pid')==child.pid and
            isinstance(r.get('requestMs'),(int,float)) and not isinstance(r['requestMs'],bool) and math.isfinite(r['requestMs']) and r['requestMs']>=0 and
            r.get('provider')==('own-window' if r['phase'].startswith('own') else 'webkit') for r in rows) and
        len({r['windowID'] for r in rows})==1 and len({r['windowFrame'] for r in rows})==1 and
        len({r['backingScale'] for r in rows})==1 and len({r['windowRect'] for r in rows})==1)
    images={r['phase']+'.png':sha(output/'capture'/(r['phase']+'.png')) for r in rows if (output/'capture'/(r['phase']+'.png')).is_file()}
    unchanged=all(sha(ROOT/n)==d for n,d in inputs.items()) and sha(binary)==before_binary and sha(info)==before_info
    valid=valid and len(images)==12 and unchanged
    receipt.update(nativeExecuted=True,nativePID=child.pid,nativeExit=code,nativeReaped=True,timedOut=timed_out,inputsUnchanged=unchanged,
        binarySHA256=before_binary,infoSHA256=before_info,imageSHA256=images,observations=rows,validStableComparison=valid,
        runtime=dict(system=platform.system(),machine=platform.machine(),version=platform.mac_ver()[0],sdk=sdk_version,xcode=xcode))
    (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print(json.dumps(dict(source=source,nativeExit=code,observations=len(rows),validStableComparison=valid,productionQualified=False)))
    return 0 if valid else 2

if __name__=='__main__':sys.exit(main())
