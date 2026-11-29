#!/bin/bash
set -euo pipefail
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
python3 - "$app" "$manual/input.log" <<'PYRUN'
import subprocess,sys,re,os,json,hashlib
from pathlib import Path
log=Path(sys.argv[2]).resolve();processes=[];outputs=[]
for selector,title,count in [('sheet','Easel live preview sheet UI checks',15),('failed-sheet','Easel live preview failed sheet UI checks',15),('history','Easel live preview history UI checks',32)]:
 part=log.with_name(selector+'.log');folder=log.parent/'screenshots'/selector;folder.mkdir(parents=True,exist_ok=True)
 command=['/usr/bin/open','-n','-W','--stdout',str(part),'--stderr',str(part),'--env','ALCOVE_LIVE_CLOSE_URL='+os.environ['ALCOVE_LIVE_CLOSE_URL'],'--env','ALCOVE_PREVIEW_HISTORY_SCREENSHOT_DIR='+str(folder),sys.argv[1],'--args',selector]
 try:result=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=240)
 except subprocess.TimeoutExpired:result=None
 output=part.read_text(errors='replace') if part.exists() else ''
 print(output,flush=True)
 if result is not None:print('OWNED_APP_LAUNCH_EXIT',selector,result.returncode,result.stdout,flush=True)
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
log.with_suffix('.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:print('FAIL: Complete nativeSheet15, failedSheet15 and fullscreenHistory32 summaries plus eight owned compositor captures required',flush=True)
sys.exit(0 if good else 1)
PYRUN
