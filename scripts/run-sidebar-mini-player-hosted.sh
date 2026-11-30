#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(xcrun --show-sdk-path)"
arch="$(uname -m)"
manual="$PWD/.build/mini-player-hosted/$arch"
app="$manual/Alcove Mini Player QA.app"
mkdir -p "$manual/cache" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
from pathlib import Path
Path(sys.argv[1]).write_bytes(plistlib.dumps({'CFBundleIdentifier':'dev.alcove.qa.mini-player','CFBundleExecutable':'MiniPlayer','CFBundleName':'Alcove Mini Player QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'}))
PY
cp -R Resources/WebsiteProtection "$app/Contents/Resources/WebsiteProtection"
cp -R Sources/Browser/ReaderAssets "$app/Contents/Resources/ReaderAssets"
flags=(-sdk "$sdk" -target "$arch-apple-macosx14.0" -module-cache-path "$manual/cache")
python3 - "$manual/build-inputs.json" <<'PYINPUT'
from pathlib import Path
import hashlib,json,subprocess,sys
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
Path(sys.argv[1]).write_text(json.dumps({'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs},indent=2)+'\n')
PYINPUT
xcrun swiftc "${flags[@]}" -emit-module -emit-library -module-name BrowserCore Sources/BrowserCore/*.swift -o "$manual/libBrowserCore.dylib" -emit-module-path "$manual/BrowserCore.swiftmodule"
sources=()
for source in Sources/Browser/*.swift; do [[ "$source" == Sources/Browser/main.swift ]] || sources+=("$source"); done
xcrun swiftc "${flags[@]}" -parse-as-library -warnings-as-errors -I "$manual" -L "$manual" -lBrowserCore -Xlinker -rpath -Xlinker "$manual" "${sources[@]}" scripts/OwnedWebsiteStores.swift scripts/MiniPlayerOwnedWindowCapture.swift scripts/SidebarMiniPlayerTestActions.swift scripts/SidebarMiniPlayerMediaChecks.swift -o "$app/Contents/MacOS/MiniPlayer"
codesign --force --sign - "$app"
port="$(mktemp "$manual/port.XXXXXX")"
python3 scripts/EaselLiveMediaFixture.py "$port" > "$manual/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -f "$port"' EXIT
for attempt in {1..500}; do [[ -s "$port" ]] && break; kill -0 "$server" 2>/dev/null || break; sleep 0.02; done
[ -s "$port" ]
export ALCOVE_LIVE_MEDIA_URL="http://127.0.0.1:$(cat "$port")/"
python3 - "$app" "$manual" <<'PYRUN'
from pathlib import Path
import hashlib,json,os,re,subprocess,sys
app=Path(sys.argv[1]).resolve();root=Path(sys.argv[2]).resolve();log=root/'input.log';captures=root/'screenshots'
build_inputs=json.loads((root/'build-inputs.json').read_text());inputs=build_inputs['inputs']
env={**os.environ,'ALCOVE_MINI_CAPTURE_ROOT':str(captures)}
result=None;timed_out=False
with log.open('wb') as output:
 child=subprocess.Popen([str(app/'Contents/MacOS/MiniPlayer')],env=env,stdout=output,stderr=subprocess.STDOUT)
 try:result=child.wait(timeout=240)
 except subprocess.TimeoutExpired:
  timed_out=True;child.terminate()
  try:result=child.wait(timeout=10)
  except subprocess.TimeoutExpired:child.kill();result=child.wait()
text=log.read_text(errors='replace');print(text,flush=True)
passes=len(re.findall(r'^PASS:',text,re.M));failures=len(re.findall(r'^FAIL:',text,re.M))
unchanged=all(Path(p).is_file() and hashlib.sha256(Path(p).read_bytes()).hexdigest()==digest for p,digest in inputs.items())
images=[]
for p in sorted(captures.glob('*-window.json')):
 record=json.loads(p.read_text());png=p.with_suffix('.png')
 assert record['contentScope']=='currentProcess' and record['permissionsRequested'] is False and record['screenRecordingStateUnchanged'] is True
 assert record['ownedProcessID']==child.pid and record['sha256']==hashlib.sha256(png.read_bytes()).hexdigest()
 images.append({'receipt':str(p.relative_to(root)),'image':str(png.relative_to(root)),'sha256':record['sha256']})
good=not timed_out and result==0 and passes==47 and failures==0 and unchanged and len(images)==4 and re.search(r'^Sidebar Mini Player media checks: 47 checked, 0 failed$',text,re.M)
receipt={'source':build_inputs['source'],'inputs':inputs,'inputsUnchangedDuringBuildAndRun':unchanged,'good':bool(good),'nativeExit':result,'timedOut':timed_out,'passCount':passes,'failCount':failures,'binarySHA256':hashlib.sha256((app/'Contents/MacOS/MiniPlayer').read_bytes()).hexdigest(),'coreSHA256':hashlib.sha256((root/'libBrowserCore.dylib').read_bytes()).hexdigest(),'architecture':os.uname().machine,'images':images,'driver':'Direct child owns NSApplication.run in a source-built QA bundle; actual exit code reaped. Real WebKit loopback audio and native NSButton target/actions in BrowserUI. Owned-window currentProcess compositor only, no TCC request. Not an installed universal-app or physical-input qualification.'}
(root/'input.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:print('FAIL: Complete47/0 native exit0 and four authenticated owned compositor captures required',flush=True)
sys.exit(0 if good else 1)
PYRUN
