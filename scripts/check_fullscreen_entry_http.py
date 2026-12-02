"""Verify the owned entry-control HTTP variants; never launch a browser."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from owned_fullscreen_site import VIDEO_SHA256

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--video', type=Path, required=True)
args = parser.parse_args()
assert hashlib.sha256(args.video.read_bytes()).hexdigest() == VIDEO_SHA256
fixture = Path(__file__).with_name('owned_fullscreen_site.py').resolve()
for variant in ['plain-space', 'plain-return', 'media-space']:
    with tempfile.TemporaryDirectory(prefix='alcove-entry-control-http-') as temporary:
        root = Path(temporary)
        command = [sys.executable, str(fixture), '--ready-file', str(root/'ready.json'),
                   '--evidence', str(root/'evidence'), '--variant', variant]
        if variant == 'media-space':
            command += ['--video', str(args.video.resolve())]
        with (root/'server.log').open('wb') as log:
            child = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic()+8
            while not (root/'ready.json').exists() and time.monotonic()<deadline:
                if child.poll() is not None:
                    raise RuntimeError((root/'server.log').read_text())
                time.sleep(.05)
            ready = json.loads((root/'ready.json').read_text())
            assert ready['variant'] == variant
            with urlopen(ready['url'], timeout=2) as response:
                page = response.read()
                policy = response.headers['Content-Security-Policy']
                assert b'<main id="panel">' in page and b'await panel.requestFullscreen()' in page
                assert b'fullscreenEnabled' in page and b'fullscreenerror' in page
                assert b'__MEDIA__' not in page
            media_url = ready['url'].replace('/owned/', '/media/')
            if variant == 'media-space':
                assert b'<video id="probe-media"' in page and "media-src 'self'" in policy
                assert ready['videoSHA256'] == VIDEO_SHA256
                with urlopen(media_url, timeout=2) as response:
                    assert hashlib.sha256(response.read()).hexdigest() == VIDEO_SHA256
                with urlopen(Request(media_url, headers={'Range':'bytes=0-1'}), timeout=2) as response:
                    assert response.status == 206 and response.read() == args.video.read_bytes()[:2]
                    assert response.headers['Content-Range'].startswith('bytes 0-1/')
                with urlopen(Request(media_url, headers={'Range':'bytes=-2'}), timeout=2) as response:
                    assert response.status == 206 and response.read() == args.video.read_bytes()[-2:]
                with urlopen(Request(media_url, headers={'Range':'bytes=0-1,4-5'}), timeout=2) as response:
                    assert response.status == 200 and hashlib.sha256(response.read()).hexdigest() == VIDEO_SHA256
                try:
                    urlopen(Request(media_url, headers={'Range':'bytes=99999999-'}), timeout=2)
                except HTTPError as error:
                    assert error.code == 416
                else:
                    raise AssertionError('Unsatisfiable media range accepted')
            else:
                assert b'<video' not in page and 'media-src' not in policy and ready['videoSHA256'] == ''
                try:
                    urlopen(media_url, timeout=2)
                except HTTPError as error:
                    assert error.code == 404
                else:
                    raise AssertionError('Plain variant exposed media')
            print('PASS: owned generic-MAIN HTTP control', variant)
        finally:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill(); child.wait(timeout=5)
            assert child.poll() is not None
