"""Same-origin, nonce-bound script requests for the actual Chromium uBlock lane."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
from threading import Lock
from time import monotonic
from urllib.parse import urlsplit


PAGE = '/ubo-probe'
CONTROL_SCRIPT = '/ubo-control.js'
AD_SCRIPT = '/ads/custom_ads.js'
PROOF = '/ubo-proof'
TEXT = 'text/plain; charset=utf-8'
HTML = 'text/html; charset=utf-8'
SCRIPT = 'text/javascript; charset=utf-8'
JSON = 'application/json; charset=utf-8'


def html(token):
    return f"""<!doctype html>
<meta charset="utf-8"><title>Alcove uBlock waiting</title>
<h1 id="result">Waiting for two scripts</h1>
<script>
const token = {json.dumps(token)};
function observe(path, label) {{
    return new Promise((done) => {{
        const script = document.createElement("script");
        script.onload = () => done(globalThis[label] === token ? "loaded" : "wrong-script");
        script.onerror = () => done("error");
        setTimeout(() => done("timeout"), 7000);
        script.src = path + "?token=" + token;
        document.head.append(script);
    }});
}}
Promise.all([
    observe({json.dumps(CONTROL_SCRIPT)}, "alcoveControl"),
    observe({json.dumps(AD_SCRIPT)}, "alcoveCandidate")
]).then(([control, ad]) => {{
    const title = "Alcove uBlock " + token + " control=" + control + " ad=" + ad;
    document.title = title;
    document.getElementById("result").textContent = title;
}});
</script>
""".encode()


class Traffic:
    def __init__(self):
        self.lock = Lock()
        self.counts = {}

    def snapshot(self):
        with self.lock:
            return {token: dict(counts) for token, counts in self.counts.items()}

    def route(self, target):
        if len(target) > 160 or not target.startswith('/') or target.startswith('//'):
            return 404, TEXT, b''
        url = urlsplit(target)
        query = re.fullmatch(r'token=([0-9a-f]{32})', url.query)
        if url.scheme or url.netloc or url.fragment or not query:
            return 404, TEXT, b''
        token = query[1]
        with self.lock:
            if url.path == PAGE:
                if token not in self.counts and len(self.counts) >= 128:
                    return 429, TEXT, b'Too many owned probes'
                counts = self.counts.setdefault(token, {'page': 0, 'control': 0, 'ad': 0})
                counts['page'] += 1
                return 200, HTML, html(token)
            counts = self.counts.get(token)
            if counts is None:
                return 404, TEXT, b''
            if url.path == PROOF:
                return 200, JSON, json.dumps({'token': token, **counts}).encode()
            if url.path == CONTROL_SCRIPT:
                counts['control'] += 1
                return 200, SCRIPT, f'globalThis.alcoveControl = "{token}";'.encode()
            if url.path == AD_SCRIPT:
                counts['ad'] += 1
                return 200, SCRIPT, f'globalThis.alcoveCandidate = "{token}";'.encode()
        return 404, TEXT, b''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', type=int, default=900)
    parser.add_argument('--records', type=Path)
    args = parser.parse_args()
    if not 1 <= args.seconds <= 1800:
        parser.error('--seconds must be within 1 to 1800')
    traffic = Traffic()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, _format, *_args):
            return

        def do_GET(self):
            status, kind, payload = traffic.route(self.path)
            self.send_response(status)
            self.send_header('Content-Type', kind)
            self.send_header('Content-Length', str(len(payload)))
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
            if kind == HTML:
                self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'self' 'unsafe-inline'")
            self.end_headers()
            self.wfile.write(payload)

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        server.timeout = 0.25
        origin = f'http://127.0.0.1:{server.server_port}'
        deadline = monotonic() + args.seconds
        try:
            print(json.dumps({'origin': origin}), flush=True)
            while monotonic() < deadline:
                server.handle_request()
        except KeyboardInterrupt:
            pass
        finally:
            if args.records is not None:
                with args.records.open('x') as output:
                    json.dump({'origin': origin, 'requests': traffic.snapshot()}, output, sort_keys=True)
                    output.write('\n')


if __name__ == '__main__':
    main()
