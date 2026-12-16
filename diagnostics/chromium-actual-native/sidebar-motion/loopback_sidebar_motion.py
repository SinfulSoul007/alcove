#!/usr/bin/env python3
"""Serve the literal sidebar motion document from one owned loopback origin."""
import argparse
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import re
import time


MOTION_HTML = b"""<!doctype html><meta charset="utf-8"><title>Owned sidebar motion</title>
<style>html,body{margin:0;min-height:3000px;background:#18cd78;font:18px system-ui}input{margin:24px}</style>
<input id="draft" value="Initial"><script>window.motionToken=Date.now().toString(36)+Math.random().toString(36)</script>"""
BLANK_HTML = b'<!doctype html><meta charset="utf-8"><title>Owned background tab</title>'


def requested_document(path, token):
    match = re.fullmatch(r'/(motion|blank)\?run=([0-9a-f]{32})', path)
    return match[1] if match and match[2] == token else None


class MotionServer(HTTPServer):
    timeout = 0.2

    def __init__(self, token):
        self.token = token
        self.requests = []
        self.overflows = 0
        super().__init__(('127.0.0.1', 0), MotionRequest)

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(1)
        return connection, address


class MotionRequest(BaseHTTPRequestHandler):
    def log_message(self, _format, *_args):
        pass

    def do_GET(self):
        if self.path == '/favicon.ico':
            self.send_response(204)
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            return
        document = requested_document(self.path, self.server.token)
        if document is None:
            self.send_error(404)
            return
        if len(self.server.requests) >= 64:
            self.server.overflows += 1
            self.send_error(429)
            return
        payload = MOTION_HTML if document == 'motion' else BLANK_HTML
        self.send_response(200)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
        self.server.requests.append(document)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--token', required=True)
    parser.add_argument('--seconds', type=int, required=True)
    parser.add_argument('--records', type=Path, required=True)
    options = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{32}', options.token) or not 1 <= options.seconds <= 200:
        parser.error('Invalid fixture token or deadline')
    with MotionServer(options.token) as server:
        origin = f'http://127.0.0.1:{server.server_port}'
        print(json.dumps({'origin': origin}), flush=True)
        deadline = time.monotonic() + options.seconds
        try:
            while time.monotonic() < deadline:
                server.handle_request()
        except KeyboardInterrupt:
            pass
        finally:
            with options.records.open('x', encoding='utf-8') as result:
                result.write(json.dumps({'origin': origin, 'token': options.token, 'requests': server.requests,
                                         'overflows': server.overflows}) + '\n')


if __name__ == '__main__':
    main()
