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

# Mini Player qualification observes sustained audible playback without crossing
# the one-second loop boundary used by the older capture fixture. Keep the
# original page and WAV byte-for-byte unchanged for those existing tests.
mini_buffer = io.BytesIO()
with wave.open(mini_buffer, 'wb') as output:
    output.setnchannels(1)
    output.setsampwidth(2)
    output.setframerate(8000)
    output.writeframes(b''.join(struct.pack('<h', round(1000 * math.sin(2 * math.pi * 220 * n / 8000))) for n in range(8000 * 60)))
MINI_TONE = mini_buffer.getvalue()
MINI_PAGE = PAGE.replace(b'/tone.wav', b'/mini-tone.wav')


def frame_page(port):
    return ('''<!doctype html><meta charset="utf-8"><title>Owned cross-origin audio</title>
<h1>Owned cross-origin audio</h1><input id="draft" value="frame parent draft">
<iframe id="audio-frame" allow="autoplay" src="http://localhost:PORT/mini-frame-child"></iframe>
<script>
window.ownedDocument=crypto.randomUUID();
window.frameCommand = action => new Promise((resolve,reject) => {
  const nonce=crypto.randomUUID(), frame=document.getElementById('audio-frame');
  const timer=setTimeout(() => {removeEventListener('message',reply);reject(Error('Owned frame reply timeout'));},4000);
  function reply(e) {
    if(e.source!==frame.contentWindow || e.origin!=='http://localhost:PORT' || e.data?.nonce!==nonce)return;
    clearTimeout(timer);removeEventListener('message',reply);
    e.data.error ? reject(Error(e.data.error)) : resolve(e.data.snapshot);
  }
  addEventListener('message',reply);
  frame.contentWindow.postMessage({type:'owned-mini-audio',nonce,action},'http://localhost:PORT');
});
</script>'''.replace('PORT', str(port))).encode()


def frame_child(port):
    return MINI_PAGE + ('''<script>
addEventListener('message',async e => {
  if(e.source!==parent || e.origin!=='http://127.0.0.1:PORT' || e.data?.type!=='owned-mini-audio')return;
  const a=document.getElementById('player');
  try {
    if(e.data.action==='play'){a.volume=0.001;await a.play();}
    const snapshot={time:a.currentTime,paused:a.paused,duration:a.duration,document:window.ownedDocument,
      origin:location.origin,form:document.getElementById('draft').value};
    parent.postMessage({nonce:e.data.nonce,snapshot},e.origin);
  } catch(error) {parent.postMessage({nonce:e.data.nonce,error:String(error)},e.origin);}
});
</script>'''.replace('PORT', str(port))).encode()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body, kind = (TONE, 'audio/wav') if self.path == '/tone.wav' else (PAGE, 'text/html; charset=utf-8')
        if self.path == '/mini-tone.wav':
            body, kind = MINI_TONE, 'audio/wav'
        elif self.path == '/mini-frame-child':
            body = frame_child(self.server.server_port)
        elif self.path == '/mini-frame':
            body = frame_page(self.server.server_port)
        elif self.path.startswith('/mini-player'):
            body = MINI_PAGE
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
