"""Observe only a normally signed reference browser on an ephemeral CI Mac."""
from pathlib import Path, PurePosixPath
import hashlib
import json
import os
import plistlib
import posixpath
import stat
import subprocess
import sys
import urllib.request
import zipfile
from reference_provenance import snapshot

if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_OS') != 'macOS' or os.uname().machine != 'arm64':
    raise SystemExit('This native discovery runs only on the disposable ARM64 macOS CI runner')
ROOT = Path('.build/chromium-reference-host').resolve()
ROOT.mkdir(parents=True,exist_ok=False)
source = subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
paths = ['scripts/ReferenceBrowserDiscovery.swift','scripts/run-reference-browser-discovery.py',
         'scripts/reference_provenance.py','scripts/check-reference-provenance.py','.github/workflows/ci.yml']
inputs = {p:sha(p) for p in paths}
for path,digest in inputs.items():
    assert hashlib.sha256(subprocess.check_output(['git','show',f'{source}:{path}'])).hexdigest() == digest
home = Path.home()
fresh_paths = [home/'Library/Application Support/com.ardia.browser',
               home/'Library/Application Support/com.netnyahoo.browser',
               home/'Library/Application Support/Ardia', home/'.config/ardia',
               home/'Library/Preferences/com.ardia.browser.plist']
assert all(not p.exists() and not p.is_symlink() for p in fresh_paths), 'Refusing a preexisting reference profile'
archive_path = ROOT/'Ardia-0.2.49.zip'
expected_archive = '8c9c7a31a409ed4ce048f8876cd1814ab9e1d8fc2580ec6eee706024b867d0e5'
with urllib.request.urlopen('https://github.com/ardia-browser/ardia/releases/download/v0.2.49/Ardia-0.2.49.zip',timeout=30) as response, archive_path.open('xb') as output:
    size = 0
    while chunk := response.read(1024*1024):
        size += len(chunk)
        assert size <= 183333546
        output.write(chunk)
assert size == 183333546 and sha(archive_path) == expected_archive
stage = ROOT/'stage'
stage.mkdir()
with zipfile.ZipFile(archive_path) as archive:
    entries = archive.infolist()
    assert 0 < len(entries) < 20000 and sum(e.file_size for e in entries) < 2*1024**3
    seen = set()
    for entry in entries:
        p = PurePosixPath(entry.filename)
        assert p.parts and p.parts[0] == 'Netnyahoo.app' and not p.is_absolute() and '..' not in p.parts
        assert p.as_posix() == entry.filename.rstrip('/') and '\\' not in entry.filename and '\0' not in entry.filename
        assert entry.filename not in seen and not entry.flag_bits & 1
        seen.add(entry.filename)
        kind = stat.S_IFMT(entry.external_attr >> 16)
        assert kind in (0,stat.S_IFDIR,stat.S_IFREG,stat.S_IFLNK)
        if kind == stat.S_IFLNK:
            target = archive.read(entry).decode()
            assert target and not target.startswith('/') and '\\' not in target and '\0' not in target
            normalized = PurePosixPath(posixpath.normpath(str(p.parent/target)))
            assert normalized.parts[0] == 'Netnyahoo.app' and '..' not in normalized.parts
    subprocess.run(['ditto','-x','-k',str(archive_path),str(stage)],check=True)
legacy_app = stage/'Netnyahoo.app'
app = stage/'Ardia.app'
assert not app.exists()
legacy_app.rename(app)  # Canonical outer name; all signed bundle bytes are preserved.
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == 'com.ardia.browser' and info['CFBundleShortVersionString'] == '0.2.49'
assert info['ArdiaEngineKey'] == '659b17962c655ecf89557597240fd2b75ef2688c'
assert info['ArdiaEngineSource'] == '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
owner = app/'Contents/MacOS'/info['CFBundleExecutable']
owner_hash = sha(owner)
plist_hash = sha(app/'Contents/Info.plist')
verification = []
for index,command in enumerate([
    ['codesign','--verify','--strict','--deep','--verbose=2',str(app)],
    ['codesign','--verify','--strict','-R','=anchor apple generic and certificate leaf[subject.OU] = "U5L5T3NGVV"',str(app)],
    ['codesign','-d','--verbose=4',str(app)],
    ['codesign','-d','--entitlements',':-',str(app)],
]):
    result = subprocess.run(command,capture_output=True)
    (ROOT/f'signature-{index}.log').write_bytes(result.stdout+result.stderr)
    verification.append(dict(command=command,exit=result.returncode))
    assert result.returncode == 0,'Normal signature verification failed; no launch'
    if index == 2:
        display = (result.stdout+result.stderr).decode()
        assert 'TeamIdentifier=U5L5T3NGVV' in display and 'flags=0x10000(runtime)' in display
    if index == 3:
        entitlements = plistlib.loads(result.stdout)
        assert not entitlements.get('com.apple.security.cs.disable-library-validation',False)
        assert not entitlements.get('com.apple.security.cs.get-task-allow',False)
sdk = subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
observer = ROOT/'ReferenceBrowserDiscovery'
command = ['xcrun','swiftc','-parse-as-library','-O','-warnings-as-errors','-sdk',sdk,
           '-target','arm64-apple-macosx14.0','-module-cache-path',str(ROOT/'cache'),
           'scripts/ReferenceBrowserDiscovery.swift','-o',str(observer)]
with (ROOT/'compile.log').open('wb') as log:
    result = subprocess.run(command,stdout=log,stderr=subprocess.STDOUT,timeout=180)
assert result.returncode == 0,(ROOT/'compile.log').read_text()
capture = ROOT/'capture'
capture.mkdir(mode=0o700)
env = {**os.environ,'ALCOVE_REFERENCE_APP':str(app),'ALCOVE_REFERENCE_OUTPUT':str(capture),
       'ALCOVE_REFERENCE_EXEC_SHA256':owner_hash}
(ROOT/'prelaunch.json').write_text(json.dumps(dict(source=source,inputs=inputs,ownerSHA256=owner_hash,infoSHA256=sha(app/'Contents/Info.plist'),archiveBundle='Netnyahoo.app',stagedBundle='Ardia.app',signatureChecks=verification,normalLaunchArguments=[]),indent=2)+'\n')
timed_out = False
with (ROOT/'native.log').open('wb') as log:
    child = subprocess.Popen([str(observer)],env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
    try:
        code = child.wait(timeout=120)
    except subprocess.TimeoutExpired:
        timed_out = True
        child.terminate()
        try: code = child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill(); code = child.wait(timeout=5)
# Cleanup can only target this newly staged bundle and exact owner hash.
cleanup = subprocess.run([str(observer),'--cleanup'],env=env,capture_output=True,text=True,timeout=30)
(ROOT/'cleanup.log').write_text(cleanup.stdout+cleanup.stderr)
cleanup_details = json.loads((capture/'cleanup.json').read_text()) if (capture/'cleanup.json').exists() else {}
data = json.loads((capture/'discovery.json').read_text()) if (capture/'discovery.json').exists() else {}
images = data.get('images',[])
images_good = bool(images) and all(Path(x['file']).name == x['file'] and sha(capture/x['file']) == x['sha256'] for x in images)
required = {'preexisting-access','normal-motion','fresh-process-context','matching-app','source-backed-intro',
            'intro-capture','intro-progress-capture','normal-skip','after-intro-capture','permission-unchanged','normal-shutdown'}
provenance = snapshot(inputs,owner,owner_hash)
unchanged = provenance['inputsUnchanged']
good = (code == 0 and not timed_out and data.get('success') is True and set(data.get('checks',[])) == required
        and len(data['checks']) == len(required) and len(images) == 3 and images_good and unchanged
        and cleanup.returncode == 0 and cleanup_details.get('matchedBefore') == 0
        and cleanup_details.get('remaining') == 0 and data.get('cleanupTerminated') is True)
receipt = dict(source=source,upstreamAppSource='2763e843ef099bfe511a3278ace3142fe7924e13',
               engineSource=info['ArdiaEngineSource'],engineKey=info['ArdiaEngineKey'],
               releaseArchiveSHA256=expected_archive,releaseArchiveBytes=size,signatureChecks=verification,
               entitlements=entitlements,ownerSHA256=owner_hash,observerSHA256=sha(observer),
               infoSHA256=plist_hash,inputs=inputs,inputsUnchanged=unchanged,postlaunchProvenance=provenance,
               nativeExit=code,nativeReaped=True,timedOut=timed_out,cleanupExit=cleanup.returncode,cleanupDetails=cleanup_details,
               checks=data.get('checks',[]),error=data.get('error'),images=images,imagesAuthenticated=images_good,
               good=good,alcoveRuntimeQualified=False,originalUBOQualified=False,
               scope='Normal signed reference-app first-run discovery; ordinary extension installation is still pending')
(ROOT/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
print((ROOT/'native.log').read_text(errors='replace'),flush=True)
print('REFERENCE_DISCOVERY',json.dumps({k:receipt[k] for k in ['good','nativeExit','timedOut','checks','error']}),flush=True)
sys.exit(0 if good else 1)
