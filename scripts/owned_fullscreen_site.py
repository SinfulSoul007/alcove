"""Owned loopback document for the installed native-input fullscreen probe."""
import argparse
import copy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from socketserver import TCPServer
import threading
import uuid

FIELDS = {'document', 'sequence', 'reason', 'draft', 'dirty', 'fullscreen', 'focused',
          'trusted', 'activation', 'width', 'height', 'error'}
REASONS = {'ready', 'input', 'focus', 'enter-click', 'entered', 'fullscreenchange', 'resize', 'error'}


class FixtureState:
    def __init__(self):
        self.lock = threading.RLock()
        self.documents = []
        self.latest = {}
        self.history = []
        self.reports = 0

    def new_document(self):
        with self.lock:
            if len(self.documents) >= 16:
                raise ValueError('Too many document requests')
            document = uuid.uuid4().hex
            self.documents.append(document)
            return document

    def accept(self, report):
        with self.lock:
            if (not isinstance(report, dict) or set(report) != FIELDS
                    or report['document'] not in self.documents
                    or type(report['sequence']) is not int or report['sequence'] <= 0
                    or report['reason'] not in REASONS
                    or any(not isinstance(report[k], str) or len(report[k]) > 512 for k in ['draft', 'focused', 'error'])
                    or any(type(report[k]) is not bool for k in ['dirty', 'fullscreen', 'trusted', 'activation'])
                    or any(type(report[k]) is not int or not 0 <= report[k] <= 8192 for k in ['width', 'height'])
                    or self.reports >= 256):
                raise ValueError('Invalid or unbounded owned report')
            self.reports += 1
            before = self.latest.get(report['document'])
            if before and report['sequence'] <= before['sequence']:
                return False
            value = dict(report)
            self.latest[report['document']] = value
            self.history.append(value)
            return True

    def snapshot(self):
        with self.lock:
            current = self.latest.get(self.documents[-1]) if self.documents else None
            return copy.deepcopy({'documents': self.documents, 'latest': current,
                                  'reports': self.reports, 'history': self.history})


PAGE = '''<!doctype html><meta charset="utf-8"><title>Owned fullscreen window</title>
<style>html,body{margin:0;font:18px system-ui;background:#18313c;color:white}
main{padding:28px;box-sizing:border-box}main:fullscreen{width:100vw;height:100vh;background:#18313c}
input,button{display:block;font:18px system-ui;margin:18px 0;padding:10px}</style>
<main id="panel"><h1>Owned fullscreen window</h1>
<input id="draft" aria-label="Owned fullscreen draft" value="Initial">
<button id="enter" type="button">Enter owned fullscreen</button></main>
<script>
const documentID=__DOCUMENT__, reportPath=__REPORT__;
const panel=document.getElementById('panel'), draft=document.getElementById('draft');
let sequence=0, trusted=false, activation=false, lastError='';
function send(reason){
 const state={document:documentID,sequence:++sequence,reason,draft:draft.value,
 dirty:draft.value!==draft.defaultValue,fullscreen:document.fullscreenElement===panel,
 focused:document.activeElement?.id??'',trusted,activation,width:innerWidth,height:innerHeight,error:lastError};
 fetch(reportPath,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(state),
 cache:'no-store',keepalive:true}).catch(()=>{});
}
draft.addEventListener('input',()=>send('input'));
document.addEventListener('focusin',()=>send('focus'));
document.addEventListener('fullscreenchange',()=>send('fullscreenchange'));
window.addEventListener('resize',()=>send('resize'));
document.getElementById('enter').addEventListener('click',async event=>{
 trusted=event.isTrusted;activation=navigator.userActivation.isActive;send('enter-click');
 try{await panel.requestFullscreen();send('entered')}catch(error){lastError=String(error).slice(0,256);send('error')}
});
send('ready');
</script>'''


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ready-file', type=Path, required=True)
    parser.add_argument('--evidence', type=Path, required=True)
    args = parser.parse_args()
    if args.ready_file.exists() or args.ready_file.is_symlink():
        raise ValueError('Ready file already exists')
    args.evidence.mkdir(parents=True, exist_ok=True)
    state = FixtureState()
    nonce = uuid.uuid4().hex
    page_path, report_path, state_path = ['/owned/' + nonce, '/report/' + nonce, '/state/' + nonce]

    class Handler(BaseHTTPRequestHandler):
        def reply(self, code, body, content_type):
            self.send_response(code)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Security-Policy', "default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline';connect-src 'self';base-uri 'none';form-action 'none'")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == page_path:
                document = state.new_document()
                body = PAGE.replace('__DOCUMENT__', json.dumps(document)).replace('__REPORT__', json.dumps(report_path)).encode()
                self.reply(200, body, 'text/html; charset=utf-8')
            elif self.path == state_path:
                self.reply(200, json.dumps(state.snapshot()).encode(), 'application/json')
            else:
                self.reply(404, b'Not found', 'text/plain')

        def do_POST(self):
            if self.path != report_path:
                self.reply(404, b'Not found', 'text/plain'); return
            try:
                length = int(self.headers.get('Content-Length', '0'))
                if not 0 < length <= 4096:
                    raise ValueError('Report length')
                report = json.loads(self.rfile.read(length))
                with state.lock:
                    state.accept(report)
                    temporary = args.evidence / 'site-state.tmp'
                    temporary.write_text(json.dumps(state.snapshot(), indent=2) + '\n')
                    temporary.replace(args.evidence / 'site-state.json')
            except (ValueError, TypeError):
                self.reply(400, b'Invalid report', 'text/plain'); return
            self.reply(200, b'{}', 'application/json')

        def log_message(self, *_):
            pass

    class Server(ThreadingHTTPServer):
        daemon_threads = True
        def server_bind(self):
            TCPServer.server_bind(self)
            self.server_name = 'localhost'
            self.server_port = self.server_address[1]

    with Server(('127.0.0.1', 0), Handler) as server:
        base = 'http://127.0.0.1:' + str(server.server_port)
        args.ready_file.parent.mkdir(parents=True, exist_ok=True)
        args.ready_file.write_text(json.dumps({'url': base + page_path, 'state': base + state_path}) + '\n')
        print('OWNED_FULLSCREEN_SITE_READY', server.server_port, flush=True)
        server.serve_forever()


if __name__ == '__main__':
    main()
