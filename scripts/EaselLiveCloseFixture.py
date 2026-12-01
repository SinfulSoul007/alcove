#!/usr/bin/env python3
"""Owned loopback page for trusted native fullscreen and tab-close input."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys
import time

PAGE = b'''<!doctype html><meta charset="utf-8"><title>Owned capture close</title>
<style>html,body{margin:0;width:800px;height:1600px;background:#dce7ef;font:24px system-ui}
#element{height:240px;background:#345;color:white}button{margin:35px;padding:20px;font:24px system-ui}
:fullscreen{background:#345}input{margin:20px;font:24px system-ui}</style>
<div id="element"><button id="enter">Enter fullscreen</button></div><input id="draft" value="original">
<script>window.ownedDocument=crypto.randomUUID();window.entry='not-requested';
enter.addEventListener('click',event=>{
 window.ownedClick={trusted:event.isTrusted,active:navigator.userActivation.isActive};
 element.requestFullscreen().then(()=>window.entry='entered').catch(e=>window.entry=String(e));
});</script>'''

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        print('OWNED_HTTP_REQUEST', round(time.monotonic(), 6), self.path, flush=True)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(PAGE)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(PAGE)
    def log_message(self, *_):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
