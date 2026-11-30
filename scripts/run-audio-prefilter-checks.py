#!/usr/bin/env python3
"""Compile unchanged browser sources and reap each original native fixture child."""
from pathlib import Path
import hashlib,json,os,re,shutil,subprocess,sys
if os.environ.get('GITHUB_ACTIONS')!='true':
    raise SystemExit('Run native fixtures only in the disposable hosted Mac job')
root=Path.cwd();out=root/'.build/audio-prefilter';out.mkdir(parents=True,exist_ok=True)
def inputs():
    return {str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted((root/folder).rglob('*')) if p.is_file() and '__pycache__' not in p.parts and p.suffix!='.pyc'}
before=inputs();receipt={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':before,'processes':[],'good':False,'expectedFailureCountMatched':False,'driver':'Each original fixture main runs in a separate directly reaped process; only the existing main-attribute combiner is used. No host GUI, site scripts, app arguments or product test hooks.'}
status=1
try:
    assert os.uname().machine=='arm64'
    manual=root/'.build/manual/arm64';manual.mkdir(parents=True,exist_ok=True)
    cache=out/'cache';cache.mkdir(exist_ok=True)
    sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip();receipt['sdk']=sdk
    flags=['-sdk',sdk,'-target','arm64-apple-macosx14.0','-module-cache-path',str(cache)]
    generated=out/'generated';generated.mkdir()
    cases=[('SidebarMiniPlayerChecks',34,'Sidebar Mini Player checks'),('SidebarMiniPlayerReviewChecks',14,'Sidebar Mini Player review checks'),('QuickBrowseLifecycleChecks',45,None)]
    with (out/'compile.log').open('wb') as log:
        subprocess.run(['python3','scripts/refresh-website-protection.py','--verify','Resources/WebsiteProtection'],check=True,stdout=log,stderr=subprocess.STDOUT)
        shutil.copytree('Sources/Browser/ReaderAssets',manual/'ReaderAssets',dirs_exist_ok=True)
        shutil.copytree('Resources/WebsiteProtection',manual/'WebsiteProtection',dirs_exist_ok=True)
        subprocess.run(['xcrun','swiftc',*flags,'-emit-module','-emit-library','-enable-testing','-module-name','BrowserCore',*[str(p) for p in sorted(Path('Sources/BrowserCore').glob('*.swift'))],'-o',str(manual/'libBrowserCore.dylib'),'-emit-module-path',str(manual/'BrowserCore.swiftmodule')],check=True,stdout=log,stderr=subprocess.STDOUT,timeout=300)
        subprocess.run(['python3','scripts/prepare-easel-live-checks.py',str(generated),*[c[0] for c in cases]],check=True,stdout=log,stderr=subprocess.STDOUT)
        sources=[str(p) for p in sorted(Path('Sources/Browser').glob('*.swift')) if p.name!='main.swift']
        binary=manual/'audio-prefilter-checks'
        if os.environ.get('VERIFY_UNAVAILABLE_MUTATION')=='1':
            canonical=Path('Sources/Browser/SidebarPlayback.swift').read_text()
            needle='if audibleOnly, SidebarAudioState.playing(in: web) != true { return nil }'
            assert canonical.count(needle)==1
            mutant=out/'mutation/SidebarPlayback.swift';mutant.parent.mkdir();mutant.write_text(canonical.replace(needle,'if audibleOnly, SidebarAudioState.playing(in: web) == false { return nil }'))
            mutant_sources=[p for p in sources if p!='Sources/Browser/SidebarPlayback.swift']+[str(mutant)]
            mutant_binary=manual/'audio-prefilter-mutation-checks'
            subprocess.run(['xcrun','swiftc',*flags,'-parse-as-library','-warnings-as-errors','-I',str(manual),'-L',str(manual),'-lBrowserCore','-Xlinker','-rpath','-Xlinker',str(manual),*mutant_sources,'scripts/OwnedWebsiteStores.swift','scripts/SidebarMiniPlayerTestActions.swift',*[str(p) for p in sorted(generated.glob('*.swift'))],'-o',str(mutant_binary)],check=True,stdout=log,stderr=subprocess.STDOUT,timeout=600)
            mutation_log=out/'unavailable-mutation.log'
            with mutation_log.open('wb') as output:
                child=subprocess.Popen([str(mutant_binary),'SidebarMiniPlayerChecks'],stdout=output,stderr=subprocess.STDOUT)
                try:code=child.wait(timeout=180)
                except subprocess.TimeoutExpired:
                    child.kill();child.wait(timeout=5);raise RuntimeError('Mutation child timed out')
            observed=mutation_log.read_text(errors='replace')
            names=re.findall(r'^FAIL: (.*)$',observed,re.M)
            expected=['Unavailable cached audio discovery completes without native media-state requests']
            matched=code==1 and child.poll() is not None and names==expected and len(re.findall(r'^PASS:',observed,re.M))==33 and 'Sidebar Mini Player checks: 34 checked, 1 failed' in observed
            receipt['unavailableMutation']={'nativeExit':code,'reaped':child.poll() is not None,'failureNames':names,'expectedFailureNames':expected,'matched':matched,'canonicalSourceSHA256':hashlib.sha256(canonical.encode()).hexdigest(),'mutantSourceSHA256':hashlib.sha256(mutant.read_bytes()).hexdigest(),'logSHA256':hashlib.sha256(mutation_log.read_bytes()).hexdigest()}
            print(observed,flush=True)
            if not matched:raise RuntimeError('Unavailable-getter mutation did not fail only its intended budget assertion')
        subprocess.run(['xcrun','swiftc',*flags,'-parse-as-library','-warnings-as-errors','-I',str(manual),'-L',str(manual),'-lBrowserCore','-Xlinker','-rpath','-Xlinker',str(manual),*sources,'scripts/OwnedWebsiteStores.swift','scripts/SidebarMiniPlayerTestActions.swift',*[str(p) for p in sorted(generated.glob('*.swift'))],'-o',str(binary)],check=True,stdout=log,stderr=subprocess.STDOUT,timeout=600)
    receipt['binarySHA256']=hashlib.sha256(binary.read_bytes()).hexdigest();receipt['coreSHA256']=hashlib.sha256((manual/'libBrowserCore.dylib').read_bytes()).hexdigest()
    for name,count,title in cases:
        log=out/(name+'.log');timed_out=False
        with log.open('wb') as output:
            child=subprocess.Popen([str(binary),name],stdout=output,stderr=subprocess.STDOUT)
            try:code=child.wait(timeout=180)
            except subprocess.TimeoutExpired:
                timed_out=True;child.terminate()
                try:code=child.wait(timeout=5)
                except subprocess.TimeoutExpired:child.kill();code=child.wait(timeout=5)
        text=log.read_text(errors='replace');print(text,flush=True)
        passes=len(re.findall(r'^PASS:',text,re.M));fails=len(re.findall(r'^FAIL:',text,re.M))
        summary=True if title is None else bool(re.search(r'^'+re.escape(title)+': '+str(count)+r' checked, '+str(fails)+r' failed$',text,re.M))
        complete=passes+fails==count and summary and not timed_out
        row={'fixture':name,'nativeExit':code,'reaped':child.poll() is not None,'timedOut':timed_out,'passCount':passes,'failCount':fails,'expectedCount':count,'complete':complete,'logSHA256':hashlib.sha256(log.read_bytes()).hexdigest()};receipt['processes'].append(row);print('OWNED_NATIVE_FIXTURE_RESULT',json.dumps(row),flush=True)
    expected=int(os.environ.get('EXPECTED_MODEL_FAILURES','0'))
    rows=receipt['processes'];receipt['expectedModelFailures']=expected
    receipt['inputsUnchanged']=before==inputs()
    receipt['good']=receipt['inputsUnchanged'] and len(rows)==3 and all(r['complete'] and r['reaped'] and r['nativeExit']==0 and r['failCount']==0 for r in rows) and receipt.get('unavailableMutation',{}).get('matched',True)
    receipt['expectedFailureCountMatched']=expected==2 and receipt['inputsUnchanged'] and len(rows)==3 and rows[0]['complete'] and rows[0]['nativeExit']==1 and rows[0]['failCount']==2 and all(r['complete'] and r['nativeExit']==0 and r['failCount']==0 for r in rows[1:])
    status=0 if receipt['good'] else 1
except Exception as error:
    receipt['driverError']=str(error);print('NATIVE_DRIVER_ERROR',str(error),flush=True)
finally:
    receipt['inputsUnchanged']=before==inputs()
    (out/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
sys.exit(status)
