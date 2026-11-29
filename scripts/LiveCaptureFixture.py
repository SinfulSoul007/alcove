#!/usr/bin/env python3
"""Owned loopback-only targets for genuine native mouse and Unicode events."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys

PAGE = """<!doctype html><meta charset="utf-8"><title>Owned live input</title>
<style>html,body{margin:0;background:#e8edf5;width:800px;height:1600px;font:24px system-ui}
button,input{position:absolute;box-sizing:border-box;font:24px system-ui}
#counter{left:180px;top:100px;width:200px;height:80px}
#draft{left:180px;top:220px;width:320px;height:60px}</style>
<button id="counter">Click me</button><input id="draft" autocomplete="off" aria-label="Owned Unicode input">
<script>window.clicks=0;window.clickTrusted=false;window.inputTrusted=false;
counter.addEventListener('click',event=>{window.clickTrusted=event.isTrusted;counter.textContent=String(++window.clicks)});
draft.addEventListener('input',event=>{window.inputTrusted=event.isTrusted});</script>""".encode()

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(PAGE)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers(); self.wfile.write(PAGE)
    def log_message(self, *_):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
