#!/bin/bash
set -euo pipefail
sdk="$(xcrun --show-sdk-path)"
arch="$(uname -m)"
manual="$PWD/.build/live-shared-preview-hosted/$arch"
app="$manual/Alcove Shared Preview QA.app"
mkdir -p "$manual/cache" "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:plistlib.dump({'CFBundleIdentifier':'dev.alcove.qa.shared-preview','CFBundleExecutable':'SharedPreview','CFBundleName':'Alcove Shared Preview QA','CFBundlePackageType':'APPL','CFBundleVersion':'1','CFBundleShortVersionString':'1','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSPrincipalClass':'NSApplication'},f)
PY
cp -R Resources/WebsiteProtection "$app/Contents/Resources/WebsiteProtection"
cp -R Sources/Browser/ReaderAssets "$app/Contents/Resources/ReaderAssets"
flags=(-sdk "$sdk" -target "$arch-apple-macosx14.0" -module-cache-path "$manual/cache")
xcrun swiftc "${flags[@]}" -emit-module -emit-library -module-name BrowserCore Sources/BrowserCore/*.swift -o "$manual/libBrowserCore.dylib" -emit-module-path "$manual/BrowserCore.swiftmodule"
sources=()
for source in Sources/Browser/*.swift; do [[ "$source" == Sources/Browser/main.swift ]] || sources+=("$source"); done
generated="$(mktemp -d "$manual/item-actions.XXXXXX")"
python3 - "$generated" <<'GENERATE'
from pathlib import Path
import sys,json,hashlib
root=Path(sys.argv[1]);inputs={}
for name in ['EaselLiveSharedPreviewChecks','EaselLiveSharedItemChecks','EaselLiveItemNavigationChecks','EaselLiveItemCancellationChecks','EaselLiveItemFullscreenChecks','EaselLiveFullscreenLifecycleChecks']:
 source=Path('scripts')/(name+'.swift');data=source.read_bytes();text=data.decode();marker='@main struct '+name
 assert text.count(marker)==1
 (root/source.name).write_text(text.replace(marker,'struct '+name,1))
 inputs[str(source)]=hashlib.sha256(data).hexdigest()
(root/'RunOwnedItemActions.swift').write_text('import AppKit\n@main struct RunOwnedItemActions {\n    @MainActor static func main() {\n        switch CommandLine.arguments.dropFirst().first {\n        case "shared-preview": EaselLiveSharedPreviewChecks.main()\n        case "shared-item": EaselLiveSharedItemChecks.main()\n        case "navigation": EaselLiveItemNavigationChecks.main()\n        case "cancellation": EaselLiveItemCancellationChecks.main()\n        case "fullscreen": EaselLiveItemFullscreenChecks.main()\n        case "lifecycle": EaselLiveFullscreenLifecycleChecks.main()\n        default: fatalError("Choose the owned item action fixture")\n        }\n    }\n}\n')
(root/'original-fixture-sha256.json').write_text(json.dumps(inputs,indent=2)+'\n')
GENERATE
xcrun swiftc "${flags[@]}" -parse-as-library -warnings-as-errors -I "$manual" -L "$manual" -lBrowserCore -Xlinker -rpath -Xlinker "$manual" "${sources[@]}" scripts/OwnedWebsiteStores.swift "$generated/"*.swift -o "$app/Contents/MacOS/SharedPreview"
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
server_log=log.with_name('server.log')
server_offset=0
for selector,title,count in [('shared-preview','Easel live shared preview checks',28),('shared-item','Easel live shared item checks',28),('navigation','Easel live item navigation checks',22),('cancellation','Easel live item cancellation checks',22),('fullscreen','Easel live item fullscreen checks',33),('lifecycle','Easel live fullscreen lifecycle checks',58)]:
 part=log.with_name(selector+'.log')
 command=['/usr/bin/open','-n','-W','--stdout',str(part),'--stderr',str(part),'--env','ALCOVE_LIVE_CLOSE_URL='+os.environ['ALCOVE_LIVE_CLOSE_URL'],sys.argv[1],'--args',selector]
 try:result=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=240)
 except subprocess.TimeoutExpired:result=None
 output=part.read_text(errors='replace') if part.exists() else ''
 print(output,flush=True)
 # Keep only the fixture's structured request events, even on a timeout.
 with server_log.open(errors='replace') as trace:
  trace.seek(server_offset)
  for line in trace:
   if re.fullmatch(r'EASEL_HTTP \d+ \d+ (page|icon) (received|sent|disconnected)\n',line):
    print(line,end='',flush=True)
  server_offset=trace.tell()
 if result is not None:print('OWNED_APP_LAUNCH_EXIT',selector,result.returncode,result.stdout,flush=True)
 good=result is not None and result.returncode==0 and re.search(r'^'+re.escape(title)+': '+str(count)+r' checked, 0 failed$',output,re.M) and len(re.findall(r'^PASS:',output,re.M))==count and not re.search(r'^FAIL:',output,re.M)
 processes.append({'fixture':selector,'launchExit':None if result is None else result.returncode,'good':bool(good),'passCount':len(re.findall(r'^PASS:',output,re.M)),'failCount':len(re.findall(r'^FAIL:',output,re.M)),'expected':count,'logSHA256':hashlib.sha256(output.encode()).hexdigest()})
 outputs.append(output)
log.write_text('\n'.join(outputs))
inputs={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for folder in ('Sources','Resources','scripts') for p in sorted(Path(folder).rglob('*')) if p.is_file()}
good=all(p['good'] for p in processes)
receipt={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'inputs':inputs,'good':good,'passCount':sum(p['passCount'] for p in processes),'failCount':sum(p['failCount'] for p in processes),'processes':processes,'binarySHA256':hashlib.sha256((Path(sys.argv[1])/'Contents/MacOS/SharedPreview').read_bytes()).hexdigest(),'coreSHA256':hashlib.sha256((log.parent/'libBrowserCore.dylib').read_bytes()).hexdigest(),'architecture':os.uname().machine,'driver':'Each unchanged original synchronous fixture main owns its own NSApplication.run; only @main attribute removed. No outer or nested event loop.'}
log.with_suffix('.json').write_text(json.dumps(receipt,indent=2)+'\n')
if not good:print('FAIL: Complete sharedPreview28, sharedItem28, navigation22, cancellation22, itemFullscreen33 and lifecycle58 summaries required',flush=True)
sys.exit(0 if good else 1)
PYRUN
