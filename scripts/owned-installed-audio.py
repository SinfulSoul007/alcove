#!/usr/bin/env python3
"""Owned sustained media with document-generated telemetry; no browser injection."""
import argparse
import hashlib
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import math
from pathlib import Path
import re
from socketserver import TCPServer
import struct
import threading
import time
from urllib.parse import parse_qs, urlsplit
import uuid
import wave

parser = argparse.ArgumentParser()
parser.add_argument('--ready-file', type=Path, required=True)
parser.add_argument('--evidence', type=Path, required=True)
args = parser.parse_args()
args.evidence.mkdir(parents=True, exist_ok=True)
buffer = io.BytesIO()
with wave.open(buffer, 'wb') as audio:
    audio.setnchannels(1); audio.setsampwidth(2); audio.setframerate(8000)
    audio.writeframes(b''.join(struct.pack('<h', round(1000 * math.sin(2 * math.pi * 220 * n / 8000))) for n in range(8000 * 60)))
tone = buffer.getvalue()
cookie_name = 'qa_owned_audio_' + uuid.uuid4().hex
clients = {}
lock = threading.Lock()
server_sequence = 0
ledger = (args.evidence / 'owned-audio-reports.jsonl').open('a', encoding='utf-8', buffering=1)


def owned_cookie(header):
    cookie = SimpleCookie()
    try: cookie.load(header or '')
    except Exception: return None
    return cookie[cookie_name].value if cookie_name in cookie else None


def page(client, role, document):
    scope = client.split('-', 1)[0]
    title = f'Owned {scope} audio source' if role == 'source' else f'Owned {scope} idle audio'
    config = json.dumps({'clientID': client, 'role': role, 'documentUUID': document,
                         'cookieName': cookie_name}, separators=(',', ':'))
    controls = '''<label>Owned audio draft<input aria-label="Owned audio draft" id="draft" value="original"></label>
<button id="start">Start owned audio</button>''' if role == 'source' else '<p>This loaded audio element is never played.</p>'
    html = '''<!doctype html><meta charset="utf-8"><title>__TITLE__</title>
<style>body{margin:0;padding:28px;background:#e4f0e9;color:#173b2b;font:20px system-ui}input,button{display:block;font:18px system-ui;margin:18px 0}</style>
<h1>__TITLE__</h1>__CONTROLS__<audio id="player" src="/tone.wav" preload="auto" loop></audio>
<script>
const config=__CONFIG__,a=document.getElementById('player'),draft=document.getElementById('draft');
window.ownedDocument=config.documentUUID;
let sequence=0,playCount=0,startClicks=0,lastStartTrusted=null,startFulfilled=false,lastError=null,queue=Promise.resolve();
function snapshot(kind){
 const ownCookie=document.cookie.split(';').map(s=>s.trim()).find(s=>s.startsWith(config.cookieName+'='));
 return {...config,kind,clientSequence:++sequence,pageTimeMS:performance.now(),wallTimeMS:Date.now(),
  paused:a.paused,currentTime:a.currentTime,readyState:a.readyState,ended:a.ended,muted:a.muted,volume:a.volume,
  duration:Number.isFinite(a.duration)?a.duration:null,playedRangeCount:a.played.length,
  draft:draft?.value ?? '',playCount,startClicks,lastStartTrusted,startFulfilled,lastError,
  visibilityState:document.visibilityState,hidden:document.hidden,ownCookie:ownCookie?.slice(config.cookieName.length+1) ?? null};
}
function report(kind){
 const body=JSON.stringify(snapshot(kind));
 queue=queue.catch(()=>{}).then(()=>fetch('/report',{method:'POST',headers:{'Content-Type':'application/json'},body,cache:'no-store',credentials:'same-origin'}));
}
for(const event of ['play','playing','pause','timeupdate','ended','error','loadedmetadata','loadeddata'])
 a.addEventListener(event,()=>{if(event==='play')playCount++;report(event)});
document.addEventListener('visibilitychange',()=>report('visibilitychange'));
draft?.addEventListener('input',()=>report('draft-input'));
document.getElementById('start')?.addEventListener('click',async event=>{
 startClicks++;lastStartTrusted=event.isTrusted;startFulfilled=false;a.volume=0.001;report('start-click');
 try{await a.play();startFulfilled=true;report('start-fulfilled')}
 catch(error){lastError=String(error);report('start-rejected')}
});
report('document-ready');setInterval(()=>report('heartbeat'),500);
</script>'''
    return html.replace('__TITLE__', title).replace('__CONTROLS__', controls).replace('__CONFIG__', config).encode()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass

    def respond(self, body, kind='application/json', status=200, cookie=None):
        self.send_response(status)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        if cookie: self.send_header('Set-Cookie', f'{cookie_name}={cookie}; Path=/; SameSite=Strict')
        self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        parsed = urlsplit(self.path)
        if parsed.path == '/tone.wav':
            self.respond(tone, 'audio/wav'); return
        if parsed.path == '/state':
            client = parse_qs(parsed.query).get('client', [''])[0]
            with lock:
                state = clients.get(client)
                body = json.dumps(state, separators=(',', ':')).encode()
            self.respond(body, status=200 if state else 404); return
        match = re.fullmatch(r'/(source|idle)/((?:normal|private)-[a-f0-9-]{36})', parsed.path)
        if not match:
            self.respond(b'{}', status=404); return
        role, client = match.groups(); document = str(uuid.uuid4())
        with lock:
            state = clients.setdefault(client, {'clientID': client, 'role': role, 'documents': [], 'reports': [], 'initialCookie': owned_cookie(self.headers.get('Cookie'))})
            if state['role'] != role:
                self.respond(b'{}', status=409); return
            state['documents'].append(document)
            (args.evidence / ('registration-' + client + '.json')).write_text(json.dumps(state, indent=2) + '\n')
        self.respond(page(client, role, document), 'text/html; charset=utf-8', cookie=client if role == 'source' else None)

    def do_POST(self):
        global server_sequence
        origin = f'http://127.0.0.1:{self.server.server_port}'
        if self.path != '/report' or self.headers.get('Origin') != origin:
            self.respond(b'{}', status=403); return
        try:
            length = int(self.headers.get('Content-Length', 0))
            if not 0 < length <= 16384: raise ValueError('size')
            report = json.loads(self.rfile.read(length))
            with lock:
                state = clients[report['clientID']]
                if report['role'] != state['role'] or report['documentUUID'] not in state['documents']: raise ValueError('identity')
                server_sequence += 1
                report.update(serverSequence=server_sequence, receivedAt=time.time(), serverMonotonic=time.monotonic(), requestCookie=owned_cookie(self.headers.get('Cookie')))
                state['reports'].append(report)
                if len(state['reports']) > 4096: raise ValueError('unbounded client')
                ledger.write(json.dumps(report, separators=(',', ':')) + '\n')
            self.respond(b'{}')
        except (ValueError, KeyError, TypeError): self.respond(b'{}', status=400)


class OwnedServer(ThreadingHTTPServer):
    daemon_threads = True
    def server_bind(self):
        TCPServer.server_bind(self)
        self.server_name = 'localhost'; self.server_port = self.server_address[1]


server = OwnedServer(('127.0.0.1', 0), Handler)
ready = {'url': f'http://127.0.0.1:{server.server_port}', 'toneSHA256': hashlib.sha256(tone).hexdigest(),
         'durationSeconds': 60, 'sampleRate': 8000, 'sampleWidth': 2, 'channels': 1,
         'cookieName': cookie_name, 'telemetry': 'Owned page fetch only; no browser JavaScript injection'}
args.ready_file.write_text(json.dumps(ready, indent=2) + '\n')
print('OWNED_INSTALLED_AUDIO_READY', json.dumps(ready), flush=True)
server.serve_forever()
