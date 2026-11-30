#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
from pathlib import Path
import hashlib,json,os,plistlib,subprocess,time
root=Path.cwd();output=root/'.build/stock-inventory-hosted';output.mkdir(parents=True)
files=['scripts/stock-inventory-control/StockInventoryControl.swift','scripts/stock-inventory-control/run-hosted.sh','scripts/EaselLiveMediaFixture.py']
inputs={p:hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in files}
app=output/'Stock Inventory Control.app';binary=app/'Contents/MacOS/StockInventoryControl';binary.parent.mkdir(parents=True)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'dev.owned-qa.stock-inventory-control','CFBundleExecutable':'StockInventoryControl','CFBundleName':'Stock Inventory Control','CFBundlePackageType':'APPL','CFBundleVersion':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'}))
sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
with (output/'compile.log').open('wb') as log:
 subprocess.run(['xcrun','swiftc','-sdk',sdk,'-target',os.uname().machine+'-apple-macosx14.0','-module-cache-path',str(output/'cache'),'-parse-as-library','-swift-version','6','-warnings-as-errors','-framework','AppKit','-framework','WebKit',files[0],'-o',str(binary)],stdout=log,stderr=subprocess.STDOUT,check=True)
subprocess.run(['codesign','--force','--sign','-',str(app)],check=True)
subprocess.run(['codesign','--verify','--strict',str(app)],check=True)
server_log=(output/'fixture.log').open('wb');server=subprocess.Popen(['python3',files[2],str(output/'port')],stdout=server_log,stderr=subprocess.STDOUT)
child=None;code=None;records=[]
try:
 fixture_started=time.monotonic();deadline=fixture_started+30
 while not (output/'port').exists():
  assert server.poll() is None and time.monotonic()<deadline,'Owned fixture failed to start'
  time.sleep(0.02)
 fixture_ready_ms=(time.monotonic()-fixture_started)*1000;port=int((output/'port').read_text());assert 0<port<65536
 with (output/'native.jsonl').open('wb') as log:
  child=subprocess.Popen([str(binary)],env={**os.environ,'STOCK_INVENTORY_BASE_URL':f'http://127.0.0.1:{port}/'},stdout=log,stderr=subprocess.STDOUT)
  try:code=child.wait(timeout=100)
  except subprocess.TimeoutExpired:
   child.terminate()
   try:code=child.wait(timeout=5)
   except subprocess.TimeoutExpired:child.kill();code=child.wait()
 for line in (output/'native.jsonl').read_text(errors='replace').splitlines():
  try:records.append(json.loads(line))
  except ValueError:pass
 summaries=[x for x in records if x.get('kind')=='summary']
 good=code==0 and len(summaries)==1 and summaries[0]['observationsComplete'] and summaries[0]['phasesCompleted']==7 and len([x for x in records if x.get('kind')=='sample'])==84
 unchanged=all(hashlib.sha256(Path(p).read_bytes()).hexdigest()==h for p,h in inputs.items())
 receipt={'fixtureReadyMilliseconds':fixture_ready_ms,'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'inputsUnchanged':unchanged,'nativeExit':code,'nativePID':child.pid,'actualChildReaped':child.poll() is not None,'observationsComplete':bool(good),'binarySHA256':hashlib.sha256(binary.read_bytes()).hexdigest(),'rawLogSHA256':hashlib.sha256((output/'native.jsonl').read_bytes()).hexdigest(),'stateVerdict':'notAssigned'}
 (output/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
 for x in records:
  if x.get('kind') in ('summary','setupFailure','observationFailure'):print(json.dumps(x))
  if x.get('kind')=='sample' and x['iteration']==3:
   print(json.dumps({'phase':x['phase'],'view':x['viewID'],'nativeBefore':x['nativeBeforeDOM'],'nativeAfter':x['nativeAfterDOM'],'audioSession':x['dom']['audioSessionState'],'media':x['dom']['media'],'experimentalCachedAudioFlag':x['experimentalCachedAudioFlag'],'webAudio':x['dom']['webAudio']}))
 print(json.dumps(receipt))
 assert good and unchanged,'Incomplete observations; inspect native.jsonl'
finally:
 if child is not None and child.poll() is None:child.terminate();child.wait(timeout=5)
 if server.poll() is None:server.terminate()
 server.wait(timeout=5);server_log.close()
PY
