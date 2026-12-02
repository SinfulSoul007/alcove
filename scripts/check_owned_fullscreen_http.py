"""Exercise only the owned loopback fixture; never launch a browser."""
from pathlib import Path
import json
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

fixture = Path(__file__).with_name('owned_fullscreen_site.py').resolve()
with tempfile.TemporaryDirectory(prefix='alcove-owned-fullscreen-http-') as temporary:
    root = Path(temporary)
    with (root / 'server.log').open('wb') as log:
        child = subprocess.Popen([sys.executable, str(fixture), '--ready-file', str(root / 'ready.json'),
                                  '--evidence', str(root / 'evidence')], stdout=log, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 8
        while not (root / 'ready.json').exists() and time.monotonic() < deadline:
            if child.poll() is not None:
                raise RuntimeError((root / 'server.log').read_text())
            time.sleep(0.05)
        ready = json.loads((root / 'ready.json').read_text())
        assert ready['url'].startswith('http://127.0.0.1:')
        with urlopen(ready['url'], timeout=2) as response:
            assert b'Enter owned fullscreen' in response.read()
        with urlopen(ready['state'], timeout=2) as response:
            state = json.load(response)
        assert len(state['documents']) == 1 and state['latest'] is None
        document = state['documents'][0]
        record = {'document': document, 'sequence': 2, 'reason': 'input', 'draft': 'HTTP dirty draft',
                  'dirty': True, 'fullscreen': False, 'focused': 'draft', 'trusted': False,
                  'activation': False, 'width': 700, 'height': 500, 'error': ''}
        endpoint = ready['state'].replace('/state/', '/report/')
        with urlopen(Request(endpoint, data=json.dumps(record).encode(), headers={'Content-Type': 'application/json'}), timeout=2) as response:
            assert response.status == 200
        with urlopen(ready['state'], timeout=2) as response:
            assert json.load(response)['latest'] == record
        invalid = dict(record, document='unissued')
        try:
            urlopen(Request(endpoint, data=json.dumps(invalid).encode()), timeout=2)
        except HTTPError as error:
            assert error.code == 400
        else:
            raise AssertionError('An unissued document report was accepted')
        print('PASS: real loopback page, state and report routes; unissued document rejected')
    finally:
        child.terminate()
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill(); child.wait()
        assert child.poll() is not None
