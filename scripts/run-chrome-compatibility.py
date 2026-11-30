#!/usr/bin/env python3
"""One-off native legacy-fixture repair witness; not a browser implementation."""
from pathlib import Path
import hashlib,json,os,re,subprocess,sys
root=Path('.build/chrome-compatibility');root.mkdir(parents=True,exist_ok=True)
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
expected=int(os.environ.get('EXPECTED_CHROME_FAILURES','0'));timed_out=False
with (root/'native.log').open('wb') as out:
    child=subprocess.Popen(['bash','scripts/build.sh','chrome-test'],stdout=out,stderr=subprocess.STDOUT)
    try:code=child.wait(timeout=600)
    except subprocess.TimeoutExpired:
        timed_out=True;child.terminate()
        try:code=child.wait(timeout=10)
        except subprocess.TimeoutExpired:child.kill();code=child.wait()
text=(root/'native.log').read_text(errors='replace');print(text,flush=True)
failures=re.findall(r'^FAIL: (.*)$',text,re.M);passes=len(re.findall(r'^PASS:',text,re.M))
unchanged=all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest()==sha for p,sha in inputs.items())
good=code==(1 if expected else 0) and not timed_out and unchanged and len(failures)==expected and passes+len(failures)==56
if expected:good=good and failures==['Pinned private page reserves only its disclosure and outer margin']
proof={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'nativeExit':code,'timedOut':timed_out,'passes':passes,'failures':failures,'expectedFailures':expected,'inputsUnchanged':unchanged,'good':good,'nativeChildReaped':child.poll() is not None}
(root/'receipt.json').write_text(json.dumps(proof,indent=2)+'\n');print('CHROME_COMPATIBILITY',json.dumps({k:v for k,v in proof.items() if k!='inputs'}),flush=True)
sys.exit(0 if good else 1)
