"""Owned loopback document for the installed native-input fullscreen probe."""
import argparse
import copy
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
from pathlib import Path
from socketserver import TCPServer
import threading
import uuid

FIELDS = {'document', 'sequence', 'reason', 'draft', 'dirty', 'fullscreen', 'focused',
          'trusted', 'activation', 'width', 'height', 'error'}
REASONS = {'ready', 'load', 'input', 'focus', 'enter-click', 'entered', 'fullscreenchange', 'fullscreenerror', 'resize', 'error', 'media'}
VIDEO_SHA256 = 'c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6'
DIAGNOSTIC_BOOL = {'fullscreenEnabled', 'documentHasFocus', 'targetConnected', 'targetOwnDocument',
                   'lastKeyTrusted', 'mediaPresent', 'activationNow'}
DIAGNOSTIC_STRINGS = {'visibility', 'readyState', 'targetNode', 'requestType', 'errorName', 'errorMessage', 'lastKey'}
DIAGNOSTIC_INTS = {'fullscreenErrors', 'mediaReadyState', 'mediaWidth', 'mediaHeight'}


def valid_diagnostic(value):
    return (isinstance(value, dict) and set(value) == DIAGNOSTIC_BOOL | DIAGNOSTIC_STRINGS | DIAGNOSTIC_INTS
            and all(type(value[k]) is bool for k in DIAGNOSTIC_BOOL)
            and all(isinstance(value[k], str) and len(value[k]) <= (512 if k == 'errorMessage' else 128) for k in DIAGNOSTIC_STRINGS)
            and all(type(value[k]) is int and 0 <= value[k] <= 8192 for k in DIAGNOSTIC_INTS)
            and value['mediaReadyState'] <= 4 and value['fullscreenErrors'] <= 16
            and value['visibility'] in ('visible', 'hidden', 'prerender')
            and value['readyState'] in ('loading', 'interactive', 'complete'))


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
            if (not isinstance(report, dict) or set(report) not in (FIELDS, FIELDS | {'diagnostic'})
                    or ('diagnostic' in report and not valid_diagnostic(report['diagnostic']))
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
            value = copy.deepcopy(report)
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
<button id="enter" type="button">Enter owned fullscreen</button></main>__MEDIA__
<script>
const documentID=__DOCUMENT__, reportPath=__REPORT__;
const panel=document.getElementById('panel'), draft=document.getElementById('draft');
const video=document.getElementById('probe-media');
let sequence=0, trusted=false, activation=false, lastError='', errorName='', errorMessage='', fullscreenErrors=0;
let lastKey='',lastKeyTrusted=false;
function send(reason){
 const diagnostic={fullscreenEnabled:document.fullscreenEnabled===true,documentHasFocus:document.hasFocus(),
 visibility:document.visibilityState,readyState:document.readyState,targetConnected:panel.isConnected,
 targetOwnDocument:panel.ownerDocument===document,targetNode:panel.nodeName,requestType:typeof panel.requestFullscreen,
 errorName,errorMessage,fullscreenErrors,lastKey,lastKeyTrusted,mediaPresent:video!==null,
 mediaReadyState:video?.readyState??0,mediaWidth:video?.videoWidth??0,mediaHeight:video?.videoHeight??0,
 activationNow:navigator.userActivation.isActive};
 const state={document:documentID,sequence:++sequence,reason,draft:draft.value,
 dirty:draft.value!==draft.defaultValue,fullscreen:document.fullscreenElement===panel,
 focused:document.activeElement?.id??'',trusted,activation,width:innerWidth,height:innerHeight,error:lastError,diagnostic};
 fetch(reportPath,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(state),
 cache:'no-store',keepalive:true}).catch(()=>{});
}
draft.addEventListener('input',()=>send('input'));
document.addEventListener('focusin',()=>send('focus'));
document.addEventListener('fullscreenchange',()=>send('fullscreenchange'));
document.addEventListener('fullscreenerror',()=>{fullscreenErrors++;send('fullscreenerror')});
document.addEventListener('keydown',event=>{lastKey=event.key.slice(0,128);lastKeyTrusted=event.isTrusted});
window.addEventListener('resize',()=>send('resize'));
window.addEventListener('load',()=>send('load'));
if(video)for(const name of ['loadedmetadata','loadeddata','canplay','error'])video.addEventListener(name,()=>send('media'));
document.getElementById('enter').addEventListener('click',async event=>{
 trusted=event.isTrusted;activation=navigator.userActivation.isActive;send('enter-click');
 try{await panel.requestFullscreen();send('entered')}catch(error){lastError=String(error).slice(0,256);
 errorName=String(error?.name??'').slice(0,128);errorMessage=String(error?.message??'').slice(0,512);send('error')}
});
send('ready');
</script>'''


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ready-file', type=Path, required=True)
    parser.add_argument('--evidence', type=Path, required=True)
    parser.add_argument('--variant', choices=['plain-space', 'plain-return', 'media-space'], default='plain-space')
    parser.add_argument('--video', type=Path)
    args = parser.parse_args()
    video = b''
    if args.variant == 'media-space':
        if args.video is None or not 0 < args.video.stat().st_size <= 2_000_000:
            raise ValueError('Media control requires the bounded pinned video')
        video = args.video.read_bytes()
        if hashlib.sha256(video).hexdigest() != VIDEO_SHA256:
            raise ValueError('Media control video digest differs')
    elif args.video is not None:
        raise ValueError('Plain controls cannot receive media')
    if args.ready_file.exists() or args.ready_file.is_symlink():
        raise ValueError('Ready file already exists')
    args.evidence.mkdir(parents=True, exist_ok=True)
    state = FixtureState()
    nonce = uuid.uuid4().hex
    page_path, report_path, state_path = ['/owned/' + nonce, '/report/' + nonce, '/state/' + nonce]
    media_path = '/media/' + nonce

    class Handler(BaseHTTPRequestHandler):
        def reply(self, code, body, content_type, extra=None):
            self.send_response(code)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            csp = "default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline';connect-src 'self';base-uri 'none';form-action 'none'"
            if video:
                csp += ";media-src 'self'"
            self.send_header('Content-Security-Policy', csp)
            for key, value in (extra or {}).items():
                self.send_header(key, value)
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == page_path:
                document = state.new_document()
                body = PAGE.replace('__DOCUMENT__', json.dumps(document)).replace('__REPORT__', json.dumps(report_path)).encode()
                media = ('<video id="probe-media" src="' + media_path + '" preload="auto" muted playsinline width="32" height="18"></video>') if video else ''
                body = body.replace(b'__MEDIA__', media.encode())
                self.reply(200, body, 'text/html; charset=utf-8')
            elif self.path == media_path and video:
                value = self.headers.get('Range')
                if value:
                    match = re.fullmatch(r'bytes=(\d+)-(\d*)', value) if len(value) <= 128 else None
                    suffix = re.fullmatch(r'bytes=-(\d+)', value) if len(value) <= 128 else None
                    if match:
                        start = int(match[1])
                        end = min(int(match[2]), len(video)-1) if match[2] else len(video)-1
                    elif suffix:
                        count = int(suffix[1])
                        start = max(0, len(video)-count) if count else len(video)
                        end = len(video)-1
                    else:
                        # RFC9110 permits ignoring unsupported Range forms.
                        self.reply(200, video, 'video/mp4', {'Accept-Ranges': 'bytes'}); return
                    if not 0 <= start <= end < len(video):
                        self.reply(416, b'', 'video/mp4', {'Content-Range': 'bytes */'+str(len(video))}); return
                    self.reply(206, video[start:end+1], 'video/mp4', {'Accept-Ranges': 'bytes',
                        'Content-Range': 'bytes '+str(start)+'-'+str(end)+'/'+str(len(video))})
                else:
                    self.reply(200, video, 'video/mp4', {'Accept-Ranges': 'bytes'})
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
        args.ready_file.write_text(json.dumps({'url': base + page_path, 'state': base + state_path,
            'variant': args.variant, 'videoSHA256': VIDEO_SHA256 if video else ''}) + '\n')
        print('OWNED_FULLSCREEN_SITE_READY', server.server_port, flush=True)
        server.serve_forever()


if __name__ == '__main__':
    main()
