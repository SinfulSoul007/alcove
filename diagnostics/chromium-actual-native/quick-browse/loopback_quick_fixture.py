#!/usr/bin/env python3
"""Owned HTTP stimulus for disposable Chromium Quick Browse qualification."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import secrets
import time


PAGES = {
    'settled': ('Quick settled canary', '<p id="marker">QUICK_SETTLED</p><a href="draft">Open draft canary</a>'),
    'after-primary': ('Quick post-primary canary', '<p id="marker">QUICK_POST_PRIMARY</p>'),
    'draft': ('Quick draft canary', '''<p id="marker">QUICK_DRAFT</p>
<label>Owned draft <input id="draft" autocomplete="off"></label>
<p id="trust">Waiting for native input</p>
<a href="rapid">Open rapid canary</a>
<script>
const draft = document.getElementById('draft');
const trust = document.getElementById('trust');
let dirty = false;
draft.addEventListener('input', event => {
  if (!event.isTrusted) return;
  dirty = draft.value.length > 0;
  trust.textContent = dirty ? 'Trusted input' : 'Draft cleared';
});
window.addEventListener('beforeunload', event => {
  if (!dirty) return;
  event.preventDefault();
  event.returnValue = '';
});
</script>'''),
    'rapid': ('Quick rapid canary', '<p id="marker">QUICK_RAPID</p>'),
}


def response(prefix, path):
    if path == f'{prefix}/start':
        return 303, {'Location': f'{prefix}/settled'}, b''
    name = path.removeprefix(prefix + '/')
    if path != f'{prefix}/{name}' or name not in PAGES:
        return 404, {}, b''
    title, content = PAGES[name]
    document = f'''<!doctype html>
<html lang="en"><meta charset="utf-8"><title>{title}</title>
<body><h1>{title}</h1>{content}</body></html>'''
    return 200, {'Content-Type': 'text/html; charset=utf-8'}, document.encode()


class LoopbackServer(HTTPServer):
    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(2)
        return connection, address


def serve(seconds):
    prefix = '/' + secrets.token_hex(12)
    requests = Counter()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            code, headers, body = response(prefix, self.path)
            if code != 404:
                requests[self.path.rsplit('/', 1)[-1]] += 1
            self.send_response(code)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            for name, value in headers.items():
                self.send_header(name, value)
            self.end_headers()
            if body:
                self.wfile.write(body)

        def log_message(self, _format, *args):
            pass

    with LoopbackServer(('127.0.0.1', 0), Handler) as server:
        server.timeout = 0.25
        base = f'http://127.0.0.1:{server.server_port}{prefix}'
        print(json.dumps({'urls': {name: f'{base}/{name}' for name in ('start', *PAGES)},
                          'durationSeconds': seconds}), flush=True)
        deadline = time.monotonic() + seconds
        try:
            while time.monotonic() < deadline:
                server.handle_request()
        except KeyboardInterrupt:
            pass
        finally:
            print(json.dumps({'ownedRequests': requests}, sort_keys=True), flush=True)


def check_pages():
    prefix = '/fixture-canary'
    assert response(prefix, f'{prefix}/start') == (303, {'Location': f'{prefix}/settled'}, b'')
    settled = response(prefix, f'{prefix}/settled')
    draft = response(prefix, f'{prefix}/draft')
    post_primary = response(prefix, f'{prefix}/after-primary')
    rapid = response(prefix, f'{prefix}/rapid')
    assert settled[0] == draft[0] == post_primary[0] == rapid[0] == 200
    assert b'QUICK_POST_PRIMARY' in post_primary[2]
    assert b'QUICK_SETTLED' in settled[2] and b'QUICK_RAPID' in rapid[2]
    assert all(canary in draft[2] for canary in (b'event.isTrusted', b'beforeunload', b'Owned draft'))
    assert all(response(prefix, path) == (404, {}, b'') for path in ('/draft', '/favicon.ico', f'{prefix}/../draft'))
    print('Owned redirect, document and refusal checks passed without opening a socket')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', type=int, default=600, help='serve for 1–900 seconds')
    parser.add_argument('--check', action='store_true', help='check fixed responses without opening a socket')
    args = parser.parse_args()
    if args.check:
        check_pages()
        return
    if not 1 <= args.seconds <= 900:
        parser.error('--seconds must be between 1 and 900')
    serve(args.seconds)


if __name__ == '__main__':
    main()
