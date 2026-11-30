#!/usr/bin/env python3
"""Compile only the titlebar boundary fixture; reap the actual native process."""
from pathlib import Path
import hashlib,json,os,plistlib,subprocess,sys

root=Path('.build/page-top-diagnostic').resolve()
root.mkdir(parents=True,exist_ok=True)
app=root/'Alcove Page Top Diagnostic.app'
mac=app/'Contents/MacOS';mac.mkdir(parents=True,exist_ok=True)
(root/'cache').mkdir(exist_ok=True)
sources=['Sources/Browser/NativeWindowChrome.swift','scripts/MiniPlayerOwnedWindowCapture.swift','scripts/PageTopClearanceProbe.swift']
inputs={p:hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in sources+['scripts/run-page-top-diagnostic.py','.github/workflows/ci.yml']}
production={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(Path('Sources').rglob('*')) if p.is_file()}
sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
arch=os.uname().machine
binary=mac/'PageTopDiagnostic'
command=['xcrun','swiftc','-sdk',sdk,'-target',arch+'-apple-macosx14.0','-module-cache-path',str(root/'cache'),'-warnings-as-errors','-parse-as-library',*sources,'-o',str(binary)]
with (root/'compile.log').open('wb') as output:
    compiled=subprocess.run(command,stdout=output,stderr=subprocess.STDOUT)
print((root/'compile.log').read_text(),flush=True)
if compiled.returncode:sys.exit(compiled.returncode)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'dev.alcove.qa.page-top','CFBundleExecutable':'PageTopDiagnostic','CFBundleName':'Alcove Page Top Diagnostic','CFBundlePackageType':'APPL','CFBundleVersion':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'}))
subprocess.run(['codesign','--force','--sign','-',str(app)],check=True)
timed_out=False
with (root/'native.log').open('wb') as output:
    child=subprocess.Popen([str(binary)],env={**os.environ,'ALCOVE_CLEARANCE_OUTPUT':str(root/'captures')},stdout=output,stderr=subprocess.STDOUT)
    try:code=child.wait(timeout=120)
    except subprocess.TimeoutExpired:
        timed_out=True;child.terminate()
        try:code=child.wait(timeout=10)
        except subprocess.TimeoutExpired:child.kill();code=child.wait()
print((root/'native.log').read_text(),flush=True)
unchanged=all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest()==sha for p,sha in {**inputs,**production}.items())
images=[]
for receipt in sorted((root/'captures').glob('*-window.json')):
    data=json.loads(receipt.read_text());png=receipt.with_suffix('.png')
    assert data['ownedProcessID']==child.pid and data['contentScope']=='currentProcess' and data['permissionsRequested'] is False and data['screenRecordingStateUnchanged'] is True
    assert hashlib.sha256(png.read_bytes()).hexdigest()==data['sha256']
    images.append({'receipt':str(receipt.relative_to(root)),'sha256':data['sha256']})
good=code==0 and not timed_out and unchanged and len(images)==3
record={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'productionInputs':production,'inputsUnchanged':unchanged,'nativeExit':code,'nativePID':child.pid,'timedOut':timed_out,'images':images,'good':good,'binarySHA256':hashlib.sha256(binary.read_bytes()).hexdigest(),'compiler':command,'scope':'Diagnostic observations only. Native toolbar source unmodified; fixture-level SwiftUI arrangement.'}
(root/'receipt.json').write_text(json.dumps(record,indent=2)+'\n')
sys.exit(0 if good else 1)
