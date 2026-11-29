#!/bin/bash
set -euo pipefail
sdk="$(xcrun --show-sdk-path)"
arch="$(uname -m)"
manual="$PWD/.build/live-composed-input-hosted/$arch"
app="$manual/Alcove Composed Input QA.app"
mkdir -p "$manual/cache" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:plistlib.dump({'CFBundleIdentifier':'dev.alcove.qa.composed-input','CFBundleExecutable':'ComposedInput','CFBundleName':'Alcove Composed Input QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'},f)
PY
cp -R Resources/WebsiteProtection "$app/Contents/Resources/WebsiteProtection"
cp -R Sources/Browser/ReaderAssets "$app/Contents/Resources/ReaderAssets"
flags=(-sdk "$sdk" -target "$arch-apple-macosx14.0" -module-cache-path "$manual/cache")
xcrun swiftc "${flags[@]}" -emit-module -emit-library -module-name BrowserCore Sources/BrowserCore/*.swift -o "$manual/libBrowserCore.dylib" -emit-module-path "$manual/BrowserCore.swiftmodule"
sources=()
for source in Sources/Browser/*.swift; do [[ "$source" == Sources/Browser/main.swift ]] || sources+=("$source"); done
xcrun swiftc "${flags[@]}" -parse-as-library -warnings-as-errors -I "$manual" -L "$manual" -lBrowserCore -Xlinker -rpath -Xlinker "$manual" "${sources[@]}" scripts/EaselLiveComposedInputChecks.swift -o "$app/Contents/MacOS/ComposedInput"
codesign --force --sign - "$app"
port="$(mktemp "$manual/port.XXXXXX")"
python3 scripts/LiveCaptureFixture.py "$port" > "$manual/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -f "$port"' EXIT
for attempt in {1..500}; do [[ -s "$port" ]] && break; kill -0 "$server" 2>/dev/null || break; sleep 0.02; done
[ -s "$port" ]
export ALCOVE_LIVE_INPUT_URL="http://127.0.0.1:$(cat "$port")/"
export ALCOVE_LIVE_COMPOSED_SCREENSHOT_DIR="$manual/screenshots"
python3 - "$app" "$manual/input.log" <<'PYRUN'
import subprocess,sys,re,os,json,hashlib
from pathlib import Path
log=Path(sys.argv[2]).resolve()
command=['/usr/bin/open','-n','-W','--stdout',str(log),'--stderr',str(log),'--env','ALCOVE_LIVE_INPUT_URL='+os.environ['ALCOVE_LIVE_INPUT_URL'],'--env','ALCOVE_LIVE_COMPOSED_SCREENSHOT_DIR='+os.environ['ALCOVE_LIVE_COMPOSED_SCREENSHOT_DIR'],sys.argv[1]]
try:
 result=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=180)
except subprocess.TimeoutExpired:
 result=None
output=log.read_text(errors='replace') if log.exists() else ''
print(output,flush=True)
if result is not None:print('OWNED_APP_LAUNCH_EXIT',result.returncode,result.stdout,flush=True)
good=result is not None and result.returncode==0 and re.search(r'^Easel live composed input checks: 38 checked, 0 failed$',output,re.M) and not re.search(r'^FAIL:',output,re.M)
captures={};captureGood=True
expected={'zoom-0.25','zoom-0.5','zoom-1.0','zoom-2.0','composed-ink','narrow'}
folder=Path(os.environ['ALCOVE_LIVE_COMPOSED_SCREENSHOT_DIR'])
for kind in expected:
 try:
  record=json.loads((folder/(kind+'-window.json')).read_text());png=folder/(kind+'-window.png')
  valid=record['case']==kind and record['method']=='SCScreenshotManager.desktopIndependentWindow' and record['contentScope']=='currentProcess' and record['permissionsRequested'] is False and record['screenRecordingStateUnchanged'] is True and record['ownedProcessID']>1 and record['ownedWindowID']>0 and record['width']>=400 and record['height']>=300 and hashlib.sha256(png.read_bytes()).hexdigest()==record['sha256']
  captures[kind]=record;captureGood=captureGood and valid
 except Exception as error:
  print('FAIL: Required owned compositor capture missing or invalid',kind,str(error),flush=True);captureGood=False
good=bool(good) and len(re.findall(r'^PASS:',output,re.M))==38 and captureGood and len({(x['ownedProcessID'],x['ownedWindowID']) for x in captures.values()})==1
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
receipt={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'launchExit':None if result is None else result.returncode,'good':good,'passCount':len(re.findall(r'^PASS:',output,re.M)),'failCount':len(re.findall(r'^FAIL:',output,re.M)),'inputs':inputs,'captures':captures,'binarySHA256':hashlib.sha256((Path(sys.argv[1])/'Contents/MacOS/ComposedInput').read_bytes()).hexdigest(),'coreSHA256':hashlib.sha256((log.parent/'libBrowserCore.dylib').read_bytes()).hexdigest(),'architecture':os.uname().machine}
log.with_suffix('.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:print('FAIL: Complete38 native assertions and six authenticated own-window compositor captures required',flush=True)
sys.exit(0 if good else 1)
PYRUN
