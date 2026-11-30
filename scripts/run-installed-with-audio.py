#!/usr/bin/env python3
"""Disposable hosted runner: own audio server + exact direct helper child status."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--helper', type=Path, required=True)
parser.add_argument('--fixture', type=Path, required=True)
parser.add_argument('--evidence', type=Path, required=True)
args = parser.parse_args()
if os.environ.get('GITHUB_ACTIONS') != 'true':
    parser.error('Run only in the dedicated disposable hosted qualification job')
root = args.evidence.resolve(); root.mkdir(parents=True, exist_ok=True)
ready = root / 'owned-audio-site.json'
if ready.exists(): parser.error('Require a fresh audio evidence directory/ready file')
helper, fixture = args.helper.resolve(), args.fixture.resolve()
helper_source = Path(__file__).resolve().with_name('InstalledAlcoveBrowserChecks.swift')
inputs = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in (helper, helper_source, fixture, Path(__file__).resolve())}
receipt = {'inputs': inputs, 'nativeExit': None, 'timedOut': False, 'helperReaped': False,
           'serverReaped': False, 'serverExit': None,
           'driver': 'Direct source-built external QA helper child, ordinary downloaded app launched only through unchanged NSWorkspace helper; no app arguments or browser source injection'}
server = child = None
status = 1


def finish(process, timeout):
    timed_out = False
    try: code = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True; process.terminate()
        try: code = process.wait(timeout=5)
        except subprocess.TimeoutExpired: process.kill(); code = process.wait(timeout=5)
    return code, timed_out


try:
    with (root / 'owned-audio-site.log').open('wb') as server_log:
        server = subprocess.Popen([sys.executable, '-u', str(fixture), '--ready-file', str(ready), '--evidence', str(root)], stdout=server_log, stderr=subprocess.STDOUT)
        receipt['serverPID'] = server.pid
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if server.poll() is not None: raise RuntimeError('Owned audio server exited before ready')
            if ready.is_file() and ready.stat().st_size > 0: break
            time.sleep(0.05)
        site = json.loads(ready.read_text())
        environment = {**os.environ, 'ALCOVE_INSTALLED_AUDIO_SITE': site['url']}
        receipt['audioSite'] = site
        with (root / 'native.log').open('wb') as output:
            child = subprocess.Popen([str(helper)], env=environment, stdout=output, stderr=subprocess.STDOUT)
            receipt['helperPID'] = child.pid
            receipt['nativeExit'], receipt['timedOut'] = finish(child, 1200)
            receipt['helperReaped'] = child.poll() is not None
        print((root / 'native.log').read_text(errors='replace'), flush=True)
        status = 0 if receipt['nativeExit'] == 0 and not receipt['timedOut'] else 1
except Exception as error:
    receipt['driverError'] = str(error)
    print('FAIL: installed audio driver', error, flush=True)
finally:
    if child is not None and not receipt['helperReaped']:
        if child.poll() is None: child.terminate()
        receipt['nativeExit'], receipt['timedOutDuringCleanup'] = finish(child, 5)
        receipt['helperReaped'] = child.poll() is not None
    if server is not None:
        receipt['serverShutdownRequested'] = server.poll() is None
        if server.poll() is None: server.terminate()
        receipt['serverExit'], receipt['serverTimeoutDuringCleanup'] = finish(server, 5)
        receipt['serverReaped'] = server.poll() is not None
    receipt['inputsUnchanged'] = all(Path(path).is_file() and hashlib.sha256(Path(path).read_bytes()).hexdigest() == value for path, value in inputs.items())
    if not receipt['inputsUnchanged']: status = 1
    (root / 'installed-native-exit.json').write_text(json.dumps(receipt, indent=2) + '\n')
sys.exit(status)
