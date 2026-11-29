#!/usr/bin/env python3
"""Owned loopback audio players; no external sites or downloaded media."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import io
import math
import struct
import sys
import wave

buffer = io.BytesIO()
with wave.open(buffer, 'wb') as output:
    output.setnchannels(1)
    output.setsampwidth(2)
    output.setframerate(8000)
    output.writeframes(b''.join(struct.pack('<h', round(1000 * math.sin(2 * math.pi * 220 * n / 8000))) for n in range(8000)))
TONE = buffer.getvalue()
PAGE = b'''<!doctype html><meta charset="utf-8"><title>Owned capture player</title>
<style>body{margin:0;background:#e8edf5;font:20px system-ui}audio{width:350px}</style>
<h1>Owned capture player</h1><audio id="player" src="/tone.wav" preload="auto" loop controls></audio>
<input id="draft" value="original"><script>window.ownedDocument=crypto.randomUUID()</script>'''


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body, kind = (TONE, 'audio/wav') if self.path == '/tone.wav' else (PAGE, 'text/html; charset=utf-8')
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
