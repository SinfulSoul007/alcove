#!/usr/bin/env python3
"""Serve the owned Chromium smoke pages and retain bounded HTTP observations."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import re
import time


STEPS = (
    'first', 'second', 'extra', 'normal-read', 'private-read', 'private-write',
    'private-check', 'normal-after', 'private-fresh',
)
WRITES = {'first': 'normal', 'private-write': 'private'}
COOKIE_NAME = 'alcove_smoke'
ALLOWED_VALUES = ('normal', 'private')
MAX_REQUESTS = 64
COOKIE_TOKEN = re.compile(r"[!#$%&'*+.^_`|~0-9A-Za-z-]+")
COOKIE_VALUE = re.compile(r'[\x21\x23-\x2b\x2d-\x3a\x3c-\x5b\x5d-\x7e]*')


def requested_step(path, token):
    match = re.fullmatch(r'/smoke/([a-z-]+)\?run=([0-9a-f]{32})', path)
    if match and match[2] == token and match[1] in STEPS:
        return match[1]
    return None


def received_cookie(headers):
    observed = None
    for header in headers:
        for part in header.split(';'):
            name, separator, value = part.strip().partition('=')
            octets = value[1:-1] if len(value) >= 2 and value[0] == value[-1] == '"' else value
            if not separator or not COOKIE_TOKEN.fullmatch(name) or not COOKIE_VALUE.fullmatch(octets):
                return 'unexpected'
            if name == COOKIE_NAME:
                if observed is not None or value not in ALLOWED_VALUES:
                    return 'unexpected'
                observed = value
    return observed or 'empty'


def page(token, step, serial, cookie):
    spec = json.dumps({'label': f'Alcove Smoke {token} {step} #{serial}', 'cookie': cookie, 'write': WRITES.get(step)})
    return f"""<!doctype html>
<meta charset="utf-8">
<title>Alcove Smoke</title>
<style>#draft{{position:fixed;left:50%;top:50%;transform:translate(-50%,-50%);}}</style>
<input id="draft" aria-label="Smoke draft" autocomplete="off">
<script>
const fixture = {spec};
const draft = document.querySelector('#draft');
if (fixture.write) localStorage.setItem('{COOKIE_NAME}', fixture.write);
const stored = localStorage.getItem('{COOKIE_NAME}');
const local = stored === null ? 'empty' : (['normal','private'].includes(stored) ? stored : 'unexpected');
function observe() {{
    const value = draft.value === '' ? 'empty' : (draft.value === 'k' ? 'k' : 'unexpected');
    document.title = fixture.label + ' cookie=' + fixture.cookie + ' local=' + local + ' draft=' + value;
}}
draft.addEventListener('input', observe);
observe();
</script>
""".encode()


class SmokeServer(HTTPServer):
    timeout = 0.2

    def __init__(self, token):
        self.token = token
        self.requests = []
        self.counts = Counter()
        super().__init__(('127.0.0.1', 0), SmokeRequest)

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(1)
        return connection, address


class SmokeRequest(BaseHTTPRequestHandler):
    def log_message(self, _format, *_args):
        pass

    def do_GET(self):
        if self.path == '/favicon.ico':
            self.send_response(204)
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            return
        step = requested_step(self.path, self.server.token)
        if step is None:
            self.send_error(404)
            return
        if len(self.server.requests) >= MAX_REQUESTS:
            self.send_error(429)
            return
        self.server.counts[step] += 1
        serial = self.server.counts[step]
        cookie = received_cookie(self.headers.get_all('Cookie', []))
        self.server.requests.append({'step': step, 'serial': serial, 'cookie': cookie})
        payload = page(self.server.token, step, serial, cookie)
        self.send_response(200)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(payload)))
        if step in WRITES:
            lifetime = '; Max-Age=1800' if step == 'first' else ''
            self.send_header('Set-Cookie', f'{COOKIE_NAME}={WRITES[step]}; Path=/; HttpOnly; SameSite=Lax{lifetime}')
        self.end_headers()
        self.wfile.write(payload)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--token', required=True)
    parser.add_argument('--seconds', type=int, required=True)
    parser.add_argument('--records', type=Path, required=True)
    options = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{32}', options.token) or not 1 <= options.seconds <= 200:
        parser.error('Invalid fixture token or deadline')
    with SmokeServer(options.token) as server:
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
                result.write(json.dumps({'origin': origin, 'token': options.token, 'requests': server.requests}) + '\n')


if __name__ == '__main__':
    main()
