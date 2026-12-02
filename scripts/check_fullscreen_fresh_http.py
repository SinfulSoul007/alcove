"""Actual loopback protocol checks; no browser or app is launched."""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import uuid


def get(url):
    try:
        with urlopen(url, timeout=4) as response:
            return response.status, json.loads(response.read())
    except HTTPError as error:
        return error.code, {}


with tempfile.TemporaryDirectory(prefix='alcove-fresh-http-') as temporary:
    root = Path(temporary); ready = root/'ready.json'
    with (root/'server.log').open('wb') as log:
        server = subprocess.Popen([sys.executable, str(Path(__file__).with_name('owned_fullscreen_site.py')),
            '--ready-file', str(ready), '--evidence', str(root/'evidence')], stdout=log, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic()+5
        while not ready.exists() and time.monotonic()<deadline:
            if server.poll() is not None: raise RuntimeError((root/'server.log').read_text())
            time.sleep(.02)
        site = json.loads(ready.read_text())
        with urlopen(site['url'], timeout=2) as response: page = response.read().decode()
        document = json.loads(re.search(r'const documentID=("[a-f0-9]+")', page)[1])
        requests = site['url'].replace('/owned/', '/sample/')+'?document='+document
        code, empty = get(requests)
        assert code == 200, f'Expected bounded owned sample route, got HTTP{code}'
        assert empty == {'token': ''}
        spec = importlib.util.spec_from_file_location('fixture_checks', Path(__file__).with_name('test_owned_fullscreen_site.py'))
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        diagnostic = module.FullscreenFixtureChecks().diagnostic(screenWidth=1024, screenHeight=768, viewportScale=1.0)
        report_url = site['url'].replace('/owned/', '/report/')

        def post(value):
            try:
                with urlopen(Request(report_url, data=json.dumps(value).encode(), headers={'Content-Type': 'application/json'}), timeout=2) as response:
                    return response.status
            except HTTPError as error: return error.code

        with ThreadPoolExecutor(max_workers=1) as pool:
            token = uuid.uuid4().hex
            pending = pool.submit(get, site['state']+'?sample='+token)
            deadline = time.monotonic()+1
            received = ''
            while not received and time.monotonic()<deadline:
                code, value = get(requests); assert code == 200
                received = value['token']
                if not received: time.sleep(.01)
            assert received == token and not pending.done(), 'A sample must wait for its page acknowledgement'
            fresh = module.report(document, 3, reason='sample', fullscreen=True, diagnostic=diagnostic, sampleToken=token)
            assert post(fresh) == 200
            code, snapshot = pending.result(timeout=3)
            assert code == 200 and snapshot['freshSample'] == fresh
            assert post(fresh) == 400, 'A consumed token must not be replayable'
            assert post(dict(fresh, sampleToken=uuid.uuid4().hex)) == 400, 'Unissued token accepted'
            assert get(site['state']+'?sample=bad')[0] == 400
            assert get(site['state']+'?sample='+token)[0] == 400, 'A token cannot be reissued'
            started = time.monotonic()
            assert get(site['state']+'?sample='+uuid.uuid4().hex)[0] == 503, 'A missing page acknowledgement must not produce a fresh sample'
            assert time.monotonic()-started < 3
            assert get(requests) == (200, {'token': ''}), 'Expired sample must be discarded'
        print('PASS: fresh owned sample acknowledgement, replay/unissued/malformed rejection and bounded missing-ack failure')
    finally:
        if server.poll() is None: server.terminate()
        try: server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill(); server.wait(timeout=5)
        assert server.poll() is not None
