from pathlib import Path
import json,subprocess,time
root=Path('.build/fullscreen/installed');seen=set()
while True:
 try:
  record=json.loads((root/'phase.json').read_text());pid=record['pid'];phase=record['phase']
  if type(pid) is int and pid>1 and phase in {'first-visible','new-folder-modal','native-export-png','native-export-html'} and (pid,phase) not in seen and time.time()-record['started']>8:
   command=subprocess.check_output(['/bin/ps','-p',str(pid),'-o','comm='],text=True).strip()
   if command==str(Path.home()/'Applications/Alcove.app/Contents/MacOS/Alcove'):
    result=subprocess.run(['/usr/bin/sample',str(pid),'1','1','-file',str(root/('owned-'+phase+'-sample.txt'))],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=15)
    (root/'owned-folder-sample-result.json').write_text(json.dumps({'pid':pid,'phase':phase,'exit':result.returncode,'scope':'Exact owned installed Alcove process only; read-only stack sample, no settings or permissions changed'})+'\n')
   seen.add((pid,phase))
 except (OSError,ValueError,KeyError,subprocess.SubprocessError):pass
 try:
  record=json.loads((root/'phase.json').read_text());pid=record['pid']
  if type(pid) is int and pid>1 and not (root/'owned-launch-crash-summary.json').exists():
   for report in (Path.home()/'Library/Logs/DiagnosticReports').glob('Alcove-*.ips'):
    if not report.is_file() or report.is_symlink() or report.stat().st_size>4*1024*1024:continue
    raw=report.read_text();parts=raw.split('\n',1)
    if len(parts)!=2:continue
    try:body=json.loads(parts[1])
    except ValueError:continue
    if body.get('pid')!=pid or body.get('procPath')!=str(Path.home()/'Applications/Alcove.app/Contents/MacOS/Alcove'):continue
    summary={k:body.get(k) for k in ['pid','procPath','exception','termination','faultingThread']}
    summary['scope']='Only the owned installed app PID and exact executable path, selected crash fields; no other report retained'
    summary['reportName']=report.name
    (root/'owned-launch-crash-summary.json').write_text(json.dumps(summary,indent=2)+'\n')
 except (OSError,ValueError,KeyError):pass
 time.sleep(2)
