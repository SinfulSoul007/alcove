from pathlib import Path
import json,subprocess,time
root=Path('.build/fullscreen/installed');seen=set()
while True:
 try:
  record=json.loads((root/'phase.json').read_text());pid=record['pid'];phase=record['phase']
  if type(pid) is int and pid>1 and phase in {'new-folder-modal','native-export-png','native-export-html'} and (pid,phase) not in seen and time.time()-record['started']>8:
   command=subprocess.check_output(['/bin/ps','-p',str(pid),'-o','comm='],text=True).strip()
   if command==str(Path.home()/'Applications/Alcove.app/Contents/MacOS/Alcove'):
    result=subprocess.run(['/usr/bin/sample',str(pid),'1','1','-file',str(root/('owned-'+phase+'-sample.txt'))],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=15)
    (root/'owned-folder-sample-result.json').write_text(json.dumps({'pid':pid,'phase':phase,'exit':result.returncode,'scope':'Exact owned installed Alcove process only; read-only stack sample, no settings or permissions changed'})+'\n')
   seen.add((pid,phase))
 except (OSError,ValueError,KeyError,subprocess.SubprocessError):pass
 time.sleep(2)
