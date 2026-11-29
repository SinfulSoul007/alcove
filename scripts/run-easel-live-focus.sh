#!/bin/bash
set -euo pipefail
sdk="$(xcrun --show-sdk-path)"
arch="$(uname -m)"
manual="$PWD/.build/live-focus-hosted/$arch"
app="$manual/Alcove Live Focus QA.app"
mkdir -p "$manual/cache" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:plistlib.dump({'CFBundleIdentifier':'dev.alcove.qa.live-focus','CFBundleExecutable':'LiveFocus','CFBundleName':'Alcove Live Focus QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'},f)
PY
cp -R Resources/WebsiteProtection "$app/Contents/Resources/WebsiteProtection"
cp -R Sources/Browser/ReaderAssets "$app/Contents/Resources/ReaderAssets"
flags=(-sdk "$sdk" -target "$arch-apple-macosx14.0" -module-cache-path "$manual/cache")
xcrun swiftc "${flags[@]}" -emit-module -emit-library -module-name BrowserCore Sources/BrowserCore/*.swift -o "$manual/libBrowserCore.dylib" -emit-module-path "$manual/BrowserCore.swiftmodule"
sources=()
for source in Sources/Browser/*.swift; do [[ "$source" == Sources/Browser/main.swift ]] || sources+=("$source"); done
xcrun swiftc "${flags[@]}" -parse-as-library -warnings-as-errors -I "$manual" -L "$manual" -lBrowserCore -Xlinker -rpath -Xlinker "$manual" "${sources[@]}" scripts/OwnedWebsiteStores.swift scripts/OwnedExtensionControllers.swift scripts/EaselLiveFocusChecks.swift -o "$app/Contents/MacOS/LiveFocus"
codesign --force --sign - "$app"
port="$(mktemp "$manual/port.XXXXXX")"
python3 scripts/ReaderFixture.py "$port" > "$manual/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -f "$port"' EXIT
for attempt in {1..500}; do [[ -s "$port" ]] && break; kill -0 "$server" 2>/dev/null || break; sleep 0.02; done
[ -s "$port" ]
export ALCOVE_LIVE_FIXTURE_URL="http://127.0.0.1:$(cat "$port")/"
python3 - "$app" "$manual/input.log" <<'PYRUN'
import subprocess,sys,re,os,json,hashlib
from pathlib import Path
log=Path(sys.argv[2]).resolve()
command=['/usr/bin/open','-n','-W','--stdout',str(log),'--stderr',str(log),'--env','ALCOVE_LIVE_FIXTURE_URL='+os.environ['ALCOVE_LIVE_FIXTURE_URL'],sys.argv[1]]
try:result=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=240)
except subprocess.TimeoutExpired:result=None
output=log.read_text(errors='replace') if log.exists() else ''
print(output,flush=True)
if result is not None:print('OWNED_APP_LAUNCH_EXIT',result.returncode,result.stdout,flush=True)
passes=len(re.findall(r'^PASS:',output,re.M));failures=len(re.findall(r'^FAIL:',output,re.M))
good=result is not None and result.returncode==0 and passes==16 and failures==0 and re.search(r'^Easel live focus checks: 16 checked, 0 failed$',output,re.M)
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
receipt={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'good':bool(good),'launchExit':None if result is None else result.returncode,'passCount':passes,'failCount':failures,'binarySHA256':hashlib.sha256((Path(sys.argv[1])/'Contents/MacOS/LiveFocus').read_bytes()).hexdigest(),'coreSHA256':hashlib.sha256((log.parent/'libBrowserCore.dylib').read_bytes()).hexdigest(),'architecture':os.uname().machine,'driver':'One original unchanged standalone main owns NSApplication.run in its own LaunchServices process. Actual AppKit window and firstResponder, real WebKit pages and native extension adapter callbacks; no simulated window focus or physical-input claim.'}
log.with_suffix('.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:print('FAIL: Full nativeFocus16 summary and complete process required',flush=True)
sys.exit(0 if good else 1)
PYRUN
