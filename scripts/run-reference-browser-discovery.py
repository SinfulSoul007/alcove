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
import time
import urllib.request
import zipfile
from reference_provenance import snapshot
from reference_observation import observations, run_cleanup
from reference_original_provenance import observe_original
from reference_blocking_fixture import observe_fixture_file

if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_OS') != 'macOS' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted' or os.uname().machine != 'arm64':
    raise SystemExit('This native discovery runs only on the disposable ARM64 macOS CI runner')
ROOT = Path('.build/chromium-reference-host').resolve()
ROOT.mkdir(parents=True,exist_ok=False)
source = subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
paths = ['scripts/ReferenceBrowserDiscovery.swift','scripts/run-reference-browser-discovery.py',
         'scripts/reference_provenance.py','scripts/check-reference-provenance.py',
         'scripts/reference_observation.py','scripts/check-reference-observation.py',
         'scripts/ReferenceActionPolicy.swift','scripts/ReferenceActionPolicyChecks.swift',
         'scripts/reference_original_provenance.py','scripts/check-reference-original-provenance.py','.github/workflows/ci.yml',
         'scripts/reference_blocking_fixture.py','scripts/check_reference_blocking_fixture.py','scripts/check_reference_blocking_http.py']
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
original_archive = ROOT/'uBlock0_1.77.4.chromium.zip'
original_digest = 'fe5c6ed9c6edfaf0dce1cff875b2629f647be40b8ac571c1a5f8fece8d22e5c4'
with urllib.request.urlopen('https://github.com/gorhill/uBlock/releases/download/1.77.4/uBlock0_1.77.4.chromium.zip',timeout=30) as response, original_archive.open('xb') as output:
    original_size = 0
    while chunk := response.read(1024*1024):
        original_size += len(chunk)
        assert original_size <= 6230574
        output.write(chunk)
assert original_size == 6230574 and sha(original_archive) == original_digest
original_stage = ROOT/'original-ubo'
original_stage.mkdir(mode=0o700)
original_inputs = {}
with zipfile.ZipFile(original_archive) as archive:
    entries = archive.infolist()
    assert 0<len(entries)<10000 and sum(e.file_size for e in entries)<512*1024**2
    names = set()
    for entry in entries:
        path = PurePosixPath(entry.filename)
        assert path.parts and path.parts[0]=='uBlock0.chromium' and not path.is_absolute() and '..' not in path.parts
        assert path.as_posix()==entry.filename.rstrip('/') and '\\' not in entry.filename and '\0' not in entry.filename
        assert path.as_posix().casefold() not in names and not entry.flag_bits&1
        names.add(path.as_posix().casefold())
        assert stat.S_IFMT(entry.external_attr>>16) in (0,stat.S_IFDIR,stat.S_IFREG)
        if not entry.is_dir():original_inputs[path.as_posix()]=hashlib.sha256(archive.read(entry)).hexdigest()
    archive.extractall(original_stage)
original_folder = original_stage/'uBlock0.chromium'
original_manifest = json.loads((original_folder/'manifest.json').read_text())
assert original_manifest['name']=='uBlock Origin' and original_manifest['version']=='1.77.4' and original_manifest['manifest_version']==2
assert 'key' not in original_manifest and 'update_url' not in original_manifest
original_snapshot = {path:sha(original_stage/path) for path in original_inputs}
assert original_snapshot==original_inputs
(ROOT/'original-inputs.json').write_text(json.dumps(dict(archiveSHA256=original_digest,archiveBytes=original_size,inputs=original_inputs,
    manifestVersion=2,name='uBlock Origin',version='1.77.4',source='official unchanged Chromium ZIP; ordinary unpacked install'),indent=2)+'\n')
sdk = subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
observer = ROOT/'ReferenceBrowserDiscovery'
command = ['xcrun','swiftc','-parse-as-library','-O','-warnings-as-errors','-sdk',sdk,
           '-target','arm64-apple-macosx14.0','-module-cache-path',str(ROOT/'cache'),
           'scripts/ReferenceBrowserDiscovery.swift','scripts/ReferenceActionPolicy.swift','-o',str(observer)]
with (ROOT/'compile.log').open('wb') as log:
    result = subprocess.run(command,stdout=log,stderr=subprocess.STDOUT,timeout=180)
assert result.returncode == 0,(ROOT/'compile.log').read_text()
policy = ROOT/'ReferenceActionPolicyChecks'
policy_command = ['xcrun','swiftc','-parse-as-library','-O','-warnings-as-errors','-sdk',sdk,
                  '-target','arm64-apple-macosx14.0','-module-cache-path',str(ROOT/'cache'),
                  'scripts/ReferenceActionPolicy.swift','scripts/ReferenceActionPolicyChecks.swift','-o',str(policy)]
with (ROOT/'policy.log').open('wb') as log:
    subprocess.run(policy_command,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=180)
    subprocess.run([str(policy)],stdout=log,stderr=subprocess.STDOUT,check=True,timeout=15)
capture = ROOT/'capture'
capture.mkdir(mode=0o700)
env = {**os.environ,'ALCOVE_REFERENCE_APP':str(app),'ALCOVE_REFERENCE_OUTPUT':str(capture),
       'ALCOVE_REFERENCE_EXEC_SHA256':owner_hash,'ALCOVE_REFERENCE_ORIGINAL_FOLDER':str(original_folder),
       'ALCOVE_REFERENCE_FIXTURE_STATE':str(ROOT/'fixture-state.json')}
(ROOT/'prelaunch.json').write_text(json.dumps(dict(source=source,inputs=inputs,ownerSHA256=owner_hash,infoSHA256=sha(app/'Contents/Info.plist'),archiveBundle='Netnyahoo.app',stagedBundle='Ardia.app',signatureChecks=verification,normalLaunchArguments=[]),indent=2)+'\n')
timed_out = False
fixture_state=ROOT/'fixture-state.json'
fixture_reaped=False
with (ROOT/'fixture.log').open('wb') as fixture_log:
    fixture_started=time.monotonic()
    fixture_process=subprocess.Popen([sys.executable,'scripts/reference_blocking_fixture.py','--state-file',str(fixture_state)],
        stdout=fixture_log,stderr=subprocess.STDOUT,start_new_session=True)
    try:
        ready_deadline=time.monotonic()+10
        while not fixture_state.exists() and time.monotonic()<ready_deadline:
            assert fixture_process.poll() is None,'owned fixture exited before readiness'
            time.sleep(.05)
        assert fixture_state.exists() and not fixture_state.is_symlink(),'owned fixture readiness'
        fixture_readiness=time.monotonic()-fixture_started
        with (ROOT/'native.log').open('wb') as log:
            child = subprocess.Popen([str(observer)],env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
            try:
                code = child.wait(timeout=300)
            except subprocess.TimeoutExpired:
                timed_out = True
                child.terminate()
                try: code = child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    child.kill(); code = child.wait(timeout=5)
    finally:
        # Owned app cleanup must run before any fallible fixture parsing.
        try:
            cleanup=run_cleanup([str(observer),'--cleanup'],env,30)
        finally:
            if fixture_process.poll() is None:fixture_process.terminate()
            try: fixture_exit=fixture_process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                fixture_process.kill();fixture_exit=fixture_process.wait(timeout=5)
            fixture_reaped=True
        (ROOT/'cleanup.log').write_text(cleanup['log'])
fixture_observation=observe_fixture_file(fixture_state)
fixture_after=fixture_observation['state']
fixture_phase_qualification=fixture_observation['phaseQualification']
fixture_good=fixture_observation['qualified']
observation = observations(capture)
cleanup_details = observation['cleanupDetails']
data = observation['data']
images = data.get('images',[])
images_good = observation['imagesAuthenticated']
extension_images = data.get('extensionImages',[])
extension_checks = data.get('extensionChecks',[])
required_extension_checks = ['restored-original-row-visible', 'original-details-open', 'original-options-control-visible', 'reference-welcome-completed', 'normal-application-role-query', 'original-options-open', 'original-my-filters-open', 'original-filter-editor-focused', 'fixture-baseline-observed', 'original-rules-entered', 'original-rules-applied', 'fixture-filtered-observed', 'original-disabled', 'fixture-disabled-observed', 'original-enabled', 'original-rules-restored', 'fixture-reenabled-observed', 'original-rules-normal-quit', 'original-rules-normal-relaunch', 'cold-restored-original-row-visible', 'original-cold-details-open', 'original-cold-options-control-visible', 'normal-cold-application-role-query', 'original-cold-options-open', 'original-cold-my-filters-open', 'original-cold-filter-editor-focused', 'original-cold-rules-restored', 'fixture-restarted-observed']
extension_good = (extension_checks == required_extension_checks and observation['extensionImagesAuthenticated']
    and isinstance(extension_images,list) and [x.get('file') for x in extension_images] == ['original-details.png', 'reference-welcome-outro.png', 'original-options.png', 'original-my-filters.png', 'fixture-baseline.png', 'original-editor-before-rules.png', 'original-rules-entered.png', 'original-rules-applied.png', 'fixture-filtered.png', 'original-before-disable.png', 'original-disabled.png', 'fixture-disabled.png', 'original-before-enable.png', 'original-enabled.png', 'original-editor-after-enable.png', 'original-rules-restored.png', 'fixture-reenabled.png', 'original-cold-restored.png', 'original-cold-details.png', 'original-cold-options.png', 'original-cold-my-filters.png', 'original-cold-rules-restored.png', 'fixture-restarted.png'])
observation_errors = cleanup['errors'] + observation['errors'] + fixture_observation['errors']
required = {'preexisting-access','normal-motion','fresh-process-context','matching-app','first-run-source-screen',
            'settings-menu-actionable','normal-settings-open','settings-capture','permission-unchanged','normal-shutdown','extensions-menu-actionable','extension-manager-open',
            'original-package-not-already-present','load-unpacked-menu','ordinary-folder-picker','unchanged-original-folder-selected',
            'original-permission-prompt','original-install-completed','normal-first-shutdown','matching-relaunch','original-install-restored'}
original_after = observe_original(original_stage,original_inputs,original_archive,original_digest)
original_unchanged = original_after['unchanged']
provenance = snapshot(inputs,owner,owner_hash)
unchanged = provenance['inputsUnchanged']
native_checks = data.get('checks',[])
checks_good = isinstance(native_checks,list) and all(isinstance(x,str) for x in native_checks) and set(native_checks)==required and len(native_checks)==len(required)
good = (code == 0 and not timed_out and data.get('success') is True and checks_good
        and fixture_good and fixture_reaped and fixture_exit in (-15,0) and extension_good and images_good and len(images) == 7 and sorted(x['file'] for x in images)==sorted(['source-setup.png','normal-settings.png','extensions-before.png','ordinary-picker.png','original-permissions.png','original-installed.png','original-restored.png']) and original_unchanged and unchanged
        and not observation_errors and cleanup['exit'] == 0 and cleanup_details.get('matchedBefore') == 0
        and cleanup_details.get('remaining') == 0 and data.get('cleanupTerminated') is True)
receipt = dict(source=source,upstreamAppSource='2763e843ef099bfe511a3278ace3142fe7924e13',
               engineSource=info['ArdiaEngineSource'],engineKey=info['ArdiaEngineKey'],
               releaseArchiveSHA256=expected_archive,releaseArchiveBytes=size,signatureChecks=verification,
               entitlements=entitlements,ownerSHA256=owner_hash,observerSHA256=sha(observer),
               infoSHA256=plist_hash,inputs=inputs,inputsUnchanged=unchanged,postlaunchProvenance=provenance,
               nativeExit=code,nativeReaped=True,timedOut=timed_out,cleanupExit=cleanup['exit'],cleanupDetails=cleanup_details,observationErrors=observation_errors,
               checks=data.get('checks',[]),error=data.get('error'),images=images,imagesAuthenticated=images_good,diagnosticImages=data.get('diagnosticImages',[]),
               extensionChecks=extension_checks,extensionImages=extension_images,extensionImagesAuthenticated=observation['extensionImagesAuthenticated'],
               extensionIdentity=data.get('extensionIdentity',{}),originalOptionsQualified=good,
               originalBlockingQualified=good,originalRulesColdRestartQualified=good,fixtureState=fixture_after,fixtureStateSHA256=fixture_observation['sha256'],fixtureObservationErrors=fixture_observation['errors'],
               fixturePhaseQualification=fixture_phase_qualification,fixtureReaped=fixture_reaped,fixtureExit=fixture_exit,fixtureReadinessSeconds=fixture_readiness,
               good=good,alcoveRuntimeQualified=False,originalUBOQualified=False,introFlowQualified=False,ordinaryOriginalUBOInstalled='original-install-completed' in native_checks,
               originalPackageSHA256=original_digest,originalMemberCount=len(original_inputs),originalFilesUnchanged=original_unchanged,originalArchiveAfterSHA256=original_after['archiveAfterSHA256'],
               scope='Signed reference original installation/restart/options and controlled baseline-filtered-disabled-reenabled-restarted request/cosmetic protocol and saved-filter normal cold restart only; general marketplace, private permissions, updates and Alcove host remain pending')
(ROOT/'receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
print((ROOT/'native.log').read_text(errors='replace'),flush=True)
print('REFERENCE_DISCOVERY',json.dumps({k:receipt[k] for k in ['good','nativeExit','timedOut','checks','error']}),flush=True)
sys.exit(0 if good else 1)
