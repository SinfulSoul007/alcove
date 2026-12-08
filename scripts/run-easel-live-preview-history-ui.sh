#!/bin/bash
set -euo pipefail
mode="${1:-}"
[[ "$mode" == "" || "$mode" == "cold-tab" ]]
sdk="$(xcrun --show-sdk-path)"
arch="$(uname -m)"
manual="$PWD/.build/live-preview-history-ui-hosted/$arch"
app="$manual/Alcove Preview History UI QA.app"
mkdir -p "$manual/cache" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:plistlib.dump({'CFBundleIdentifier':'dev.alcove.qa.preview-history-ui','CFBundleExecutable':'PreviewHistoryUI','CFBundleName':'Alcove Preview History UI QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'},f)
PY
cp -R Resources/WebsiteProtection "$app/Contents/Resources/WebsiteProtection"
cp -R Sources/Browser/ReaderAssets "$app/Contents/Resources/ReaderAssets"
flags=(-sdk "$sdk" -target "$arch-apple-macosx14.0" -module-cache-path "$manual/cache")
xcrun swiftc "${flags[@]}" -emit-module -emit-library -module-name BrowserCore Sources/BrowserCore/*.swift -o "$manual/libBrowserCore.dylib" -emit-module-path "$manual/BrowserCore.swiftmodule"
sources=()
for source in Sources/Browser/*.swift; do [[ "$source" == Sources/Browser/main.swift ]] || sources+=("$source"); done
xcrun swiftc "${flags[@]}" -parse-as-library -warnings-as-errors -I "$manual" -L "$manual" -lBrowserCore -Xlinker -rpath -Xlinker "$manual" "${sources[@]}" scripts/OwnedWebsiteStores.swift scripts/EaselLivePreviewHistoryUIChecks.swift -o "$app/Contents/MacOS/PreviewHistoryUI"
codesign --force --sign - "$app"
port="$(mktemp "$manual/port.XXXXXX")"
python3 scripts/EaselLiveCloseFixture.py "$port" > "$manual/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -f "$port"' EXIT
for attempt in {1..500}; do [[ -s "$port" ]] && break; kill -0 "$server" 2>/dev/null || break; sleep 0.02; done
[ -s "$port" ]
export ALCOVE_LIVE_CLOSE_URL="http://127.0.0.1:$(cat "$port")/"
python3 - "$app" "$manual/input.log" "$mode" <<'PYRUN'
import subprocess,sys,re,os,json,hashlib
from contextlib import ExitStack
from pathlib import Path
import resource
import signal
import time

LOG_LIMIT = 32 * 1024
LOG_PREFIXES = ('WebFullScreenManagerProxy::enterFullScreen(',
                '-[WKFullScreenWindowController enterFullScreen:](')


def webkit_log_command(executable):
    messages = ' OR '.join('eventMessage BEGINSWITH ' + json.dumps(prefix) for prefix in LOG_PREFIXES)
    predicate = (f'processImagePath == {json.dumps(str(executable), ensure_ascii=False)} AND '
                 f'subsystem == "com.apple.WebKit" AND category == "Fullscreen" AND ({messages})')
    return ['/usr/bin/log', 'stream', '--type', 'log', '--level', 'default', '--style', 'json',
            '--color', 'none', '--timeout', '250', '--predicate', predicate]


def limit_collector_output():
    # The collector writes two regular files, each capped by the kernel.
    resource.setrlimit(resource.RLIMIT_FSIZE, (LOG_LIMIT, LOG_LIMIT))


def launch_fixture(command):
    try:
        return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
    except subprocess.TimeoutExpired:
        return None


def run_cold_fixture(command, executable, directory):
    paths = {'stdout': directory / 'cold-tab-fullscreen-log.json',
             'stderr': directory / 'cold-tab-fullscreen-log.stderr'}
    collector_command = webkit_log_command(executable)
    record = {'command': collector_command, 'path': str(executable), 'fileLimit': LOG_LIMIT,
              'exit': None, 'forcedStop': False, 'stopRequested': False}
    with ExitStack() as files:
        collector = None
        opened = {}
        try:
            for stream, path in paths.items():
                opened[stream] = files.enter_context(path.open('wb'))
            collector = subprocess.Popen(collector_command, stdin=subprocess.DEVNULL,
                                         stdout=opened['stdout'], stderr=opened['stderr'],
                                         preexec_fn=limit_collector_output)
            record['collectorPID'] = collector.pid
        except (OSError, subprocess.SubprocessError) as exc:
            record['startError'] = str(exc)
        try:
            record['launchStartedAtNs'] = time.time_ns()
            result = launch_fixture(command)
        finally:
            record['launchEndedAtNs'] = time.time_ns()
            if collector is not None:
                # Only the owned collector receives signals. The timeout is also
                # enforced by log stream if the driver itself is interrupted.
                time.sleep(0.35)
                if collector.poll() is None:
                    collector.send_signal(signal.SIGINT)
                    record['stopRequested'] = True
                try:
                    record['exit'] = collector.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    collector.kill()
                    record['exit'] = collector.wait(timeout=2)
                    record['forcedStop'] = True
    record['files'] = {}
    for stream in opened:
        path = paths[stream]
        try:
            data = path.read_bytes()
        except OSError as exc:
            record['readError'] = str(exc)
            continue
        record['files'][stream] = {'name': path.name, 'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
    return result, record


def webkit_log_summary(record, app_output, directory):
    result = {'status': 'inconclusive', 'reason': 'collector unavailable or interrupted', **record}
    if any(file['bytes'] >= LOG_LIMIT for file in record['files'].values()):
        result['reason'] = 'collector reached its byte limit'
        return result
    if not record['stopRequested'] or record['forcedStop'] or record['exit'] not in (0, -signal.SIGINT):
        return result
    if set(record['files']) != {'stdout', 'stderr'}:
        result['reason'] = 'collector files unavailable'
        return result
    try:
        diagnostics = (directory / record['files']['stderr']['name']).read_text()
        if any(line.strip() and not line.startswith('Filtering the log data using ') for line in diagnostics.splitlines()):
            result['reason'] = 'collector reported stderr'
            return result
        raw = (directory / record['files']['stdout']['name']).read_text()
        if raw.startswith('Filtering the log data using '):
            raw = raw.partition('\n')[2]
        events = json.loads(raw)
    except (OSError, ValueError):
        result['reason'] = 'missing or unreadable collector JSON'
        return result
    pids = re.findall(r'^EASEL_COLD_TAB_PROCESS (\d+)$', app_output, re.M)
    if len(pids) != 1 or int(pids[0]) <= 1 or not isinstance(events, list) or not events:
        result['reason'] = 'no events or no unique owned fixture PID'
        return result
    if not all(isinstance(event, dict) and event.get('processID') == int(pids[0])
               and event.get('processImagePath') == record['path']
               and event.get('subsystem') == 'com.apple.WebKit' and event.get('category') == 'Fullscreen'
               and isinstance(event.get('eventMessage'), str) and event['eventMessage'].startswith(LOG_PREFIXES)
               for event in events):
        result['reason'] = 'collector event scope differs from the owned fixture'
        return result
    result.update(status='matching-records', ownedPID=int(pids[0]), recordCount=len(events))
    del result['reason']
    return result


log=Path(sys.argv[2]).resolve();processes=[];outputs=[]
cold_tab = sys.argv[3] == 'cold-tab'
cases = [('sheet','Easel live preview sheet UI checks',15),('failed-sheet','Easel live preview failed sheet UI checks',15),('history','Easel live preview history UI checks',32)]
if cold_tab:
 cases = [('cold-tab', 'EASEL_COLD_TAB_PROBE_COMPLETE', 0)]
for selector,title,count in cases:
 part=log.with_name(selector+'.log');folder=log.parent/'screenshots'/selector;folder.mkdir(parents=True,exist_ok=True)
 command=['/usr/bin/open','-n','-W','--stdout',str(part),'--stderr',str(part),'--env','ALCOVE_LIVE_CLOSE_URL='+os.environ['ALCOVE_LIVE_CLOSE_URL'],'--env','ALCOVE_PREVIEW_HISTORY_SCREENSHOT_DIR='+str(folder),sys.argv[1],'--args',selector]
 if cold_tab:
  executable = (Path(sys.argv[1]) / 'Contents/MacOS/PreviewHistoryUI').resolve(strict=True)
  result, webkit_log = run_cold_fixture(command, executable, log.parent)
 else:
  result = launch_fixture(command)
 output=part.read_text(errors='replace') if part.exists() else ''
 print(output,flush=True)
 if result is not None:print('OWNED_APP_LAUNCH_EXIT',selector,result.returncode,result.stdout,flush=True)
 if cold_tab:
  states = [int(value) for value in re.findall(r'^EASEL_COLD_TAB_FULLSCREEN_STATE (\d+)$', output, re.M)]
  entries = [json.loads(line) for line in re.findall(r'^EASEL_FULLSCREEN_ENTRY (\{.*\})$', output, re.M)]
  attempts = [entry for entry in entries if entry['stage'] in ('request-returned', 'request-rejected')]
  attempt = attempts[0] if len(attempts) == 1 else {}
  request = attempt.get('dom') or {}
  before = request.get('before') or {}
  admitted = (request.get('requested') is True and bool(request.get('requestID'))
              and before.get('visibility') == 'visible' and bool(before.get('token'))
              and all(before.get(flag) is True for flag in ('focused', 'fullscreenEnabled', 'connected', 'userActivation')))
  complete = (result is not None and result.returncode == 0 and admitted
              and attempt.get('stage') == 'request-returned' and states[:1] == [0] and 2 in states and states[-1:] == [0]
              and len(re.findall(r'^'+title+r'$', output, re.M)) == 1 and not re.search(r'^FAIL:', output, re.M))
  outcome = ('entered-and-restored' if complete else
             'request-rejected' if admitted and attempt.get('stage') == 'request-rejected' else 'incomplete')
  processes.append({'fixture':selector, 'launchExit':None if result is None else result.returncode,
                    'good':complete, 'outcome':outcome, 'nativeStates':states, 'request':attempt,
                    'passCount':0, 'failCount':len(re.findall(r'^FAIL:',output,re.M)), 'expected':0, 'captures':{},
                    'logSHA256':hashlib.sha256(output.encode()).hexdigest()})
  outputs.append(output)
  continue
 good=result is not None and result.returncode==0 and re.search(r'^'+re.escape(title)+': '+str(count)+r' checked, 0 failed$',output,re.M) and len(re.findall(r'^PASS:',output,re.M))==count and not re.search(r'^FAIL:',output,re.M)
 captures={};captureGood=True
 expected={'native-save-sheet','native-save-window'} if selector=='sheet' else {'native-failed-save-sheet','native-failed-save-window'} if selector=='failed-sheet' else {'native-save-sheet','native-save-window','undo','redo'}
 for kind in expected:
  try:
   record=json.loads((folder/(kind+'-window.json')).read_text());png=folder/(kind+'-window.png')
   valid=record['case']==kind and record['method']=='SCScreenshotManager.desktopIndependentWindow' and record['contentScope']=='currentProcess' and record['permissionsRequested'] is False and record['screenRecordingStateUnchanged'] is True and record['ownedProcessID']>1 and record['ownedWindowID']>0 and record['width']>=400 and record['height']>=300 and hashlib.sha256(png.read_bytes()).hexdigest()==record['sha256']
   captures[kind]=record;captureGood=captureGood and valid
  except Exception as error:
   print('FAIL: Owned native UI capture missing or invalid',selector,kind,str(error),flush=True);captureGood=False
 good=bool(good) and captureGood
 processes.append({'fixture':selector,'launchExit':None if result is None else result.returncode,'good':bool(good),'passCount':len(re.findall(r'^PASS:',output,re.M)),'failCount':len(re.findall(r'^FAIL:',output,re.M)),'expected':count,'captures':captures,'logSHA256':hashlib.sha256(output.encode()).hexdigest()})
 outputs.append(output)
log.write_text('\n'.join(outputs))
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
good=all(p['good'] for p in processes)
receipt={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'good':good,'passCount':sum(p['passCount'] for p in processes),'failCount':sum(p['failCount'] for p in processes),'processes':processes,'binarySHA256':hashlib.sha256((Path(sys.argv[1])/'Contents/MacOS/PreviewHistoryUI').read_bytes()).hexdigest(),'coreSHA256':hashlib.sha256((log.parent/'libBrowserCore.dylib').read_bytes()).hexdigest(),'architecture':os.uname().machine,'driver':'One unchanged fixture main owns NSApplication.run in each LaunchServices process; success-sheet, failed-sheet and history modes are selected by arguments. Undo uses the native key-equivalent API; Redo selects its actual native menu item. Physical keyboard qualification is separate. No main rewriting or nested event loop.'}
if cold_tab:
 receipt['driver'] = 'One cold ordinary tab, one request, passive native state observations. Separate from the Easel criteria and captures.'
 receipt['webkitLog'] = webkit_log_summary(webkit_log, outputs[0], log.parent)
 print('EASEL_COLD_TAB_WEBKIT_LOG', receipt['webkitLog']['status'], receipt['webkitLog'].get('reason', ''), flush=True)
log.with_suffix('.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:
 if cold_tab:print('FAIL: Cold ordinary tab fullscreen comparison:',processes[0]['outcome'],flush=True)
 else:print('FAIL: Complete nativeSheet15, failedSheet15 and fullscreenHistory32 summaries plus eight owned compositor captures required',flush=True)
sys.exit(0 if good else 1)
PYRUN
