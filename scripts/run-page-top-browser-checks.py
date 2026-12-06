#!/usr/bin/env python3
"""Reap the full production-view regression and unchanged native chrome checks."""
from pathlib import Path
import hashlib,json,os,plistlib,re,subprocess,sys

root=Path('.build/page-top-browser').resolve();root.mkdir(parents=True,exist_ok=True)
(root/'cache').mkdir(exist_ok=True)
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
inputs['.github/workflows/ci.yml']=hashlib.sha256(Path('.github/workflows/ci.yml').read_bytes()).hexdigest()
source=subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()
sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip();arch=os.uname().machine
flags=['-sdk',sdk,'-target',arch+'-apple-macosx14.0','-module-cache-path',str(root/'cache'),'-warnings-as-errors']
def compile(name,args):
    with (root/(name+'-compile.log')).open('wb') as output: result=subprocess.run(['xcrun','swiftc',*flags,*args],stdout=output,stderr=subprocess.STDOUT)
    if result.returncode:
        print((root/(name+'-compile.log')).read_text(),flush=True);sys.exit(result.returncode)
compile('core',['-emit-module','-emit-library','-module-name','BrowserCore',*[str(p) for p in sorted(Path('Sources/BrowserCore').glob('*.swift'))],'-o',str(root/'libBrowserCore.dylib'),'-emit-module-path',str(root/'BrowserCore.swiftmodule')])
app=root/'Alcove Page Top QA.app';mac=app/'Contents/MacOS';resources=app/'Contents/Resources';mac.mkdir(parents=True,exist_ok=True);resources.mkdir(exist_ok=True)
import shutil
shutil.copytree('Resources/WebsiteProtection',resources/'WebsiteProtection',dirs_exist_ok=True)
shutil.copytree('Sources/Browser/ReaderAssets',resources/'ReaderAssets',dirs_exist_ok=True)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'dev.alcove.qa.page-top-browser','CFBundleExecutable':'PageTopBrowser','CFBundleName':'Alcove Page Top QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'}))
sources=[str(p) for p in sorted(Path('Sources/Browser').glob('*.swift')) if p.name!='main.swift']
compile('browser',['-parse-as-library','-I',str(root),'-L',str(root),'-lBrowserCore','-Xlinker','-rpath','-Xlinker',str(root),*sources,'scripts/OwnedWebsiteStores.swift','scripts/OwnedExtensionControllers.swift','scripts/MiniPlayerOwnedWindowCapture.swift','scripts/PageTopBrowserChecks.swift','-o',str(mac/'PageTopBrowser')])
compile('fullscreen',['-parse-as-library','Sources/Browser/NativeChromeToolbarLeases.swift','Sources/Browser/NativeWindowChrome.swift','scripts/NativeChromeFullscreenChecks.swift','-o',str(root/'NativeChromeFullscreen')])
subprocess.run(['codesign','--force','--sign','-',str(app)],check=True)
def run(name,command,seconds,env):
    timed_out=False
    with (root/(name+'.log')).open('wb') as output:
        child=subprocess.Popen(command,env=env,stdout=output,stderr=subprocess.STDOUT)
        try:code=child.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            timed_out=True;child.terminate()
            try:code=child.wait(timeout=10)
            except subprocess.TimeoutExpired:child.kill();code=child.wait()
    log=(root/(name+'.log')).read_text(errors='replace');print(log,flush=True)
    return {'exit':code,'pid':child.pid,'timedOut':timed_out,'passes':len(re.findall(r'^PASS:',log,re.M)),'failures':re.findall(r'^FAIL: (.*)$',log,re.M),'log':log}
negative_env={**os.environ,'ALCOVE_CLEARANCE_TEST_MUTATION':'reset-draft-on-second-collapse'}
negative_env.pop('ALCOVE_CLEARANCE_OUTPUT',None)
negative=run('dirty-draft-reset-negative',[str(mac/'PageTopBrowser')],150,negative_env)
browser=run('browser',[str(mac/'PageTopBrowser')],150,{**os.environ,'ALCOVE_CLEARANCE_TEST_MUTATION':'','ALCOVE_CLEARANCE_OUTPUT':str(root/'captures')})
fullscreen=run('fullscreen',[str(root/'NativeChromeFullscreen')],180,os.environ.copy())
expected=int(os.environ.get('EXPECTED_PAGE_FAILURES','0'))
unchanged=all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest()==sha for p,sha in inputs.items())
images=[]
for path in sorted((root/'captures').glob('*-window.json')):
    record=json.loads(path.read_text());png=path.with_suffix('.png')
    assert record['contentScope']=='currentProcess' and record['permissionsRequested'] is False and record['screenRecordingStateUnchanged'] is True and record['ownedProcessID']==browser['pid']
    assert hashlib.sha256(png.read_bytes()).hexdigest()==record['sha256']
    images.append({'receipt':str(path.relative_to(root)),'sha256':record['sha256']})
expected_names=all('removes redundant pinned page clearance' in name or 'Find is visible immediately below' in name for name in browser['failures'])
negative_names=[scope+' '+suffix for scope in ('normal','private') for suffix in ('collapsed-again preserves the document and its unsaved draft','repinned-wide preserves the document and its unsaved draft','dismissing Find preserves the original page draft')]
negative_good=negative['exit']==1 and not negative['timedOut'] and negative['passes']==62 and negative['failures']==negative_names and re.search(r'^Page top browser checks: 68 checked, 6 failed$',negative['log'],re.M) is not None
good=negative_good and browser['exit']==(1 if expected else 0) and not browser['timedOut'] and len(browser['failures'])==expected and expected_names and re.search(r'^Page top browser checks: 68 checked, '+str(expected)+r' failed$',browser['log'],re.M) is not None and fullscreen['exit']==0 and not fullscreen['timedOut'] and not fullscreen['failures'] and fullscreen['passes']>0 and unchanged and len(images)==12
browser.pop('log');fullscreen.pop('log');negative.pop('log')
record={'source':source,'inputs':inputs,'inputsUnchanged':unchanged,'expectedFailures':expected,'negativeControl':negative,'browser':browser,'fullscreen':fullscreen,'images':images,'good':good,'binarySHA256':hashlib.sha256((mac/'PageTopBrowser').read_bytes()).hexdigest(),'scope':'Source-built complete production primary windows; no ordinary installed-app, physical-input or whole-browser certification.'}
(root/'receipt.json').write_text(json.dumps(record,indent=2)+'\n')
print('PAGE_TOP_QUALIFICATION',json.dumps({'good':good,'negativeControl':negative,'browser':browser,'fullscreen':fullscreen,'images':len(images)}),flush=True)
sys.exit(0 if good else 1)
