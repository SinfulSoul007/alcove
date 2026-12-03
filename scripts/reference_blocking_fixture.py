"""Owned loopback evidence for causal original-extension blocking checks."""
import math
import re

PHASES=('baseline','filtered','disabled','reenabled','restarted')
BLOCKED_PHASES=('filtered','reenabled','restarted')


def qualify_phase(state,phase):
    if not isinstance(state,dict) or phase not in PHASES:return False
    nonce=state.get('nonce')
    if not isinstance(nonce,str) or not re.fullmatch('[0-9a-f]{32}',nonce):return False
    rows=state.get('phases')
    row=rows.get(phase) if isinstance(rows,dict) else None
    if not isinstance(row,dict):return False
    counts=[row.get(k) for k in ('pageRequests','allowedRequests','targetRequests')]
    if any(type(x) is not int or x<0 for x in counts) or counts[0]<1 or counts[1]<1:return False
    if row.get('rejectedReports',0)!=0:return False
    reports=row.get('reports')
    if not isinstance(reports,list) or len(reports)!=1 or not isinstance(reports[0],dict):return False
    r=reports[0]
    if r.get('nonce')!=nonce or r.get('phase')!=phase or r.get('ready') is not True:return False
    if r.get('allowedLoaded') is not True or r.get('allowedEvent')!='load':return False
    height=r.get('cosmeticHeight')
    if type(height) not in (int,float) or not math.isfinite(height) or height<0:return False
    if phase in BLOCKED_PHASES:
        return (counts[2]==0 and r.get('targetLoaded') is False and r.get('targetEvent')=='error'
            and r.get('cosmeticDisplay')=='none' and height==0)
    return (counts[2]>=1 and r.get('targetLoaded') is True and r.get('targetEvent')=='load'
        and r.get('cosmeticDisplay')=='block' and r.get('cosmeticVisibility')=='visible' and height>=16)


def qualify_sequence(state):
    if not all(qualify_phase(state,p) for p in PHASES):return False
    sequence=[state['phases'][p].get('reportSequence') for p in PHASES]
    return (all(type(n) is int and n>0 for n in sequence) and len(set(sequence))==len(sequence)
        and sequence==sorted(sequence))



def observe_fixture_file(path):
    from pathlib import Path
    import hashlib,json
    result=dict(state={},sha256=None,errors=[],phaseQualification={p:False for p in PHASES},qualified=False)
    try:
        raw=Path(path).read_bytes();result['sha256']=hashlib.sha256(raw).hexdigest()
        if len(raw)>1024*1024:raise ValueError('fixture too large')
        state=json.loads(raw)
        if not isinstance(state,dict):raise ValueError('expected fixture object')
        result['state']=state
        result['phaseQualification']={p:qualify_phase(state,p) for p in PHASES}
        result['qualified']=qualify_sequence(state)
    except (OSError,ValueError,TypeError,OverflowError) as error:
        result['errors']=[type(error).__name__+': fixture state could not be observed']
        result['phaseQualification']={p:False for p in PHASES};result['qualified']=False
    return result

import argparse
import copy
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import threading
import socketserver
import time

PAGE='''<!doctype html><meta charset="utf-8"><title>Alcove blocking fixture</title>
<style>body{margin:24px;font:18px system-ui}#marker{display:block;min-height:24px;padding:12px;background:#efd}pre{white-space:pre-wrap}</style>
<h1>Alcove blocking fixture</h1><p id="case"></p>
<div id="marker" data-alcove-filter="__NONCE__">Cosmetic control</div><pre id="result">Waiting for resource results</pre>
<script>
const c=__CONFIG__;
document.querySelector('#case').textContent='Case '+c.phase+' / '+c.nonce;
window.__alcoveAllowed=null;window.__alcoveTarget=null;
function load(kind){return new Promise(resolve=>{
  let done=false;const script=document.createElement('script');
  function finish(event){if(done)return;done=true;clearTimeout(timer);resolve(event);}
  script.onload=()=>finish('load');script.onerror=()=>finish('error');
  const timer=setTimeout(()=>finish('timeout'),3000);
  script.src='/resource/'+c.nonce+'/'+c.phase+'/'+kind+'.js';document.head.appendChild(script);
});}
(async()=>{
  const [allowedEvent,targetEvent]=await Promise.all([load('allowed'),load('target')]);
  await new Promise(r=>setTimeout(r,500));
  await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));
  const marker=document.querySelector('#marker'),style=getComputedStyle(marker),token=c.nonce+'/'+c.phase;
  const report={nonce:c.nonce,phase:c.phase,ready:true,allowedLoaded:window.__alcoveAllowed===token,
    allowedEvent,targetLoaded:window.__alcoveTarget===token,targetEvent,
    cosmeticDisplay:style.display,cosmeticVisibility:style.visibility,cosmeticHeight:marker.getBoundingClientRect().height};
  document.querySelector('#result').textContent='Fixture '+c.nonce+' '+c.phase+' allowed='+allowedEvent+' target='+targetEvent+' cosmetic='+style.display;
  try{const r=await fetch('/report/'+c.nonce+'/'+c.phase,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(report)});
    document.querySelector('#result').textContent+=r.ok?' recorded':' report rejected';
  }catch{document.querySelector('#result').textContent+=' report failed';}
})();
</script>'''

REPORT_KEYS={'nonce','phase','ready','allowedLoaded','allowedEvent','targetLoaded','targetEvent','cosmeticDisplay','cosmeticVisibility','cosmeticHeight'}

class _Session:
    def __init__(self,path,nonce,port):
        self.path=Path(path);self.lock=threading.Lock()
        if self.path.exists() or self.path.is_symlink():raise FileExistsError(self.path)
        if not re.fullmatch('[0-9a-f]{32}',nonce):raise ValueError('expected32hexnonce')
        self.base=f'http://127.0.0.1:{port}'
        self.state=dict(version=1,nonce=nonce,baseURL=self.base,reportCount=0,
            urls={p:f'{self.base}/case/{nonce}/{p}' for p in PHASES},
            rules=f'|{self.base}/resource/{nonce}/*/target.js|$script\n127.0.0.1##[data-alcove-filter="{nonce}"]\n',
            phases={p:dict(pageRequests=0,allowedRequests=0,targetRequests=0,reports=[],rejectedReports=0) for p in PHASES})
        with self.path.open('x') as stream:json.dump(self.state,stream,allow_nan=False)
    def save(self):
        temporary=self.path.with_name(self.path.name+'.pending')
        with temporary.open('x') as stream:json.dump(self.state,stream,allow_nan=False)
        temporary.replace(self.path)
    def count(self,phase,key):
        with self.lock:self.state['phases'][phase][key]+=1;self.save()
    def accept(self,phase,report):
        if not isinstance(report,dict) or set(report)!=REPORT_KEYS:return 400
        if report['nonce']!=self.state['nonce'] or report['phase']!=phase or report['ready'] is not True:return 400
        if any(type(report[k]) is not bool for k in ('allowedLoaded','targetLoaded')):return 400
        if any(report[k] not in ('load','error','timeout') for k in ('allowedEvent','targetEvent')):return 400
        if any(not isinstance(report[k],str) or len(report[k])>32 for k in ('cosmeticDisplay','cosmeticVisibility')):return 400
        height=report['cosmeticHeight']
        if type(height) not in (int,float) or not math.isfinite(height) or height<0:return 400
        with self.lock:
            row=self.state['phases'][phase]
            if row['reports']:
                row['rejectedReports']+=1;self.save();return 409
            self.state['reportCount']+=1;row['reportSequence']=self.state['reportCount']
            row['reports'].append(copy.deepcopy(report));self.save();return 200


class _LoopbackHTTPServer(ThreadingHTTPServer):
    def server_bind(self):
        # HTTPServer's reverse lookup is unnecessary for this literal-only fixture.
        socketserver.TCPServer.server_bind(self)
        self.server_name='127.0.0.1'
        self.server_port=self.server_address[1]


def create_server(state_path,nonce=None):
    class Handler(BaseHTTPRequestHandler):
        def send(self,status,body=b'',kind='text/plain; charset=utf-8'):
            self.send_response(status);self.send_header('Content-Type',kind);self.send_header('Content-Length',str(len(body)))
            self.send_header('Cache-Control','no-store')
            self.send_header('Content-Security-Policy',"default-src 'none'; script-src 'self' 'unsafe-inline'; connect-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'")
            self.end_headers();self.wfile.write(body)
        def route(self):
            if self.headers.get('Host')!=f'127.0.0.1:{self.server.server_port}':self.send(421);return None
            parts=self.path.split('/')
            if len(parts)<4 or parts[0]!='' or parts[2]!=self.server.session.state['nonce'] or parts[3] not in PHASES:
                self.send(404);return None
            return parts
        def do_GET(self):
            parts=self.route()
            if parts is None:return
            session=self.server.session;phase=parts[3]
            if parts[1]=='case' and len(parts)==4:
                session.count(phase,'pageRequests')
                page=PAGE.replace('__NONCE__',parts[2]).replace('__CONFIG__',json.dumps(dict(nonce=parts[2],phase=phase)))
                self.send(200,page.encode(),'text/html; charset=utf-8');return
            if parts[1]=='resource' and len(parts)==5 and parts[4] in ('allowed.js','target.js'):
                target=parts[4]=='target.js';session.count(phase,'targetRequests' if target else 'allowedRequests')
                property_name='__alcoveTarget' if target else '__alcoveAllowed'
                body=('window.'+property_name+'='+json.dumps(parts[2]+'/'+phase)+';').encode()
                self.send(200,body,'application/javascript; charset=utf-8');return
            self.send(404)
        def do_POST(self):
            parts=self.route()
            if parts is None:return
            session=self.server.session
            if parts[1]!='report' or len(parts)!=4:self.send(404);return
            if self.headers.get('Origin')!=session.base or self.headers.get('Referer')!=session.state['urls'][parts[3]]:
                self.send(403);return
            try:
                length=int(self.headers.get('Content-Length','0'))
                if length<=0 or length>4096 or self.headers.get('Content-Type')!='application/json':raise ValueError('report envelope')
                def reject_constant(_):raise ValueError('nonfiniteJSON')
                report=json.loads(self.rfile.read(length),parse_constant=reject_constant)
            except (ValueError,UnicodeError):self.send(400);return
            self.send(session.accept(parts[3],report))
        def log_message(self,*_args):pass
    server=_LoopbackHTTPServer(('127.0.0.1',0),Handler)
    try:server.session=_Session(state_path,nonce or secrets.token_hex(16),server.server_port)
    except BaseException:server.server_close();raise
    return server


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--state-file',required=True,type=Path);args=parser.parse_args()
    started=time.monotonic();print(json.dumps({'stage':'creating-loopback-server'}),flush=True)
    with create_server(args.state_file) as server:
        print(json.dumps({'stage':'fixture-ready','seconds':time.monotonic()-started,'port':server.server_port}),flush=True)
        server.serve_forever(poll_interval=.1)

if __name__=='__main__':main()
