#!/usr/bin/env python3
"""Owned loopback page for trusted native fullscreen and tab-close input."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from itertools import count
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
    request_numbers = count(1)

    def do_GET(self):
        # The browser fetches /favicon.ico after each finished navigation.
        # A successful HTML response sends the page to WebKit's image decoder.
        icon = self.path.partition('?')[0] == '/favicon.ico'
        number = next(self.request_numbers)

        # Correlate simultaneous loads with the native fixture's clock. Never
        # write the request target, headers or document tokens to CI logs.
        def trace(event):
            kind = 'icon' if icon else 'page'
            print(f'EASEL_HTTP {time.time_ns() // 1_000_000} {number} {kind} {event}', flush=True)

        trace('received')
        try:
            self.send_page(icon)
        except ConnectionError:
            trace('disconnected')
            return
        trace('sent')

    def send_page(self, icon):
        body = b'' if icon else PAGE
        self.send_response(404 if icon else 200)
        if not icon:
            self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *_):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
