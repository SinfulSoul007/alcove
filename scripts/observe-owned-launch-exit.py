"""Observe stderr from the exact owned app after its failed first LS launch.

This is a diagnostic direct launch, never an installed UI qualification pass.
"""
from pathlib import Path
import json, os, subprocess

root = Path('.build/fullscreen/installed')
assert os.environ.get('GITHUB_ACTIONS') == 'true'
record = json.loads((root/'phase.json').read_text())
assert record['phase'] == 'first-visible' and type(record['pid']) is int and record['pid'] > 1
path = Path.home()/'Applications/Alcove.app/Contents/MacOS/Alcove'
assert Path(os.environ['ALCOVE_INSTALLED_APP'])/'Contents/MacOS/Alcove' == path
# Do not open a second copy when the original process remains alive.
state = subprocess.run(['/bin/ps', '-p', str(record['pid']), '-o', 'comm='], stdout=subprocess.PIPE, text=True)
if state.returncode == 0:
    print('Owned original launch remains alive; direct launch observation skipped')
    raise SystemExit(0)
log = root/'owned-direct-launch.log'
with log.open('wb') as output:
    process = subprocess.Popen([str(path)], stdout=output, stderr=subprocess.STDOUT)
    timed_out = False
    try:
        code = process.wait(timeout=30)
    except subprocess.TimeoutExpired:
        timed_out = True
        # Scope sampling and termination to this exact still-owned child.
        actual = subprocess.check_output(['/bin/ps', '-p', str(process.pid), '-o', 'comm='], text=True).strip()
        assert actual == str(path)
        try:
            subprocess.run(['/usr/bin/sample', str(process.pid), '1', '1', '-file', str(root/'owned-direct-launch-sample.txt')], timeout=15, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        finally:
            process.terminate()
            try:
                code = process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                code = process.wait(timeout=5)
result = {'pid': process.pid, 'exit': code, 'timeout': timed_out, 'originalLaunchPID': record['pid'],
          'scope': 'Direct diagnostic execution of the unchanged owned installed app after its LS process exited. No environment injection, settings or permission change. This is not an ordinary UI pass.'}
(root/'owned-direct-launch-result.json').write_text(json.dumps(result, indent=2)+'\n')
print(json.dumps(result))
data = log.read_bytes()
print(data[:16384].decode(errors='replace'))
if len(data) > 16384:
    print('Additional startup output retained only in the scoped artifact')
