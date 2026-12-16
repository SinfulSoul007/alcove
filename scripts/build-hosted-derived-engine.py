#!/usr/bin/env python3
"""Build the pinned derived framework on a hosted macOS Actions runner."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import time


REPOSITORY = Path(__file__).resolve().parents[1]
ARDIA_COMMIT = '4a1798f6c0b6fed46834c88ca51e9c8c278074c2'
CHROMIUM = '158.0.8127.88'
CHROMIUM_COMMIT = '0cefb18236a23db1ebb6b2bc040fbbaf8cbe759e'
CHROMIUM_URL = 'https://chromium.googlesource.com/chromium/src.git'
DEPS_SHA = 'db3d3a3f508dd4210446814aa977d6ef9e4a046194b04a94ad6a0d3ea5f39017'
DEPOT_COMMIT = 'd18cd705fdb3541d6ff3dd5202c1e0b30f7383fc'
DEPOT_TREE = '1581b48144e47def98f21fb8027ee7f2919b8b66'
# Exact d18cd705 bootstrap/manifest.txt plus its resolved mac-arm64 version.
DEPOT_PYTHON_PACKAGE = 'infra/3pp/tools/cpython3/mac-arm64'
DEPOT_PYTHON_INSTANCE = 'dl9bUIZGl7f8pb51Mu3HiNfyngIPmCaS-aoII_eAklUC'
DEPOT_PYTHON_BOOTSTRAP = 'bootstrap-2@3.11.8.chromium.35_bin'
DEPOT_CIPD_ARM_SHA256 = 'c94d10dc389f673a20949d5189253171cb5b4c8304551bea9b878724198393ee'
DEPOT_BOOTSTRAP_INPUTS = {
    'bootstrap/manifest.txt': '43c2e05335e57b031b8e908492ec57cd15f95bac3ee4832158fb7274b3e9b2a3',
    'bootstrap/manifest.versions': '586b796554b96714ce6a781cb6500a3311f62d092ca350cbf43939cdc1e2a3e3',
    'python-bin/python3': '21060d3e7a5a32f3e316ce80e65eebc69ea7d77c9cc6250699fd17c8f3c32820',
    'cipd': 'f64569f1bf5a3978724af8901af51b6462e4e8a64510b405e66c9dce3f1b55bc',
    'cipd_client_version': 'cbab09df049517ad7b30f913b7d0a9a874fc05de0bdc04705729d32eea62bf2b',
    'cipd_client_version.digests': 'ecb176103973d19929c9ac8b7c63fcc2d03f7efebd74d19bb277d642a1c249ca',
}
# Immobilize the public Ardia latest resolution from the source preflight.
SISO_INSTANCE = 'i1RV4fe2DNLszZ8Hm_4TstFisVmEMrE53mzWvccP_1IC'
HELIUM = (
    ('helium', 'https://github.com/imputnet/helium-chromium.git', '0.22.4',
     '41a32da3ed31e0c4a550b7f317f5ab095deee1c9', 'helium-chromium-0.22.4.tar.gz',
     'ebd45ff6963a6ac359a57a128cd55f619eb852d6898c4dc913ec6647bbd0d3a0'),
    ('helium-macos', 'https://github.com/imputnet/helium-macos.git', '0.22.4.1',
     '0b5bf1274dfce6aa8163060d9a7172fd7bac409b', 'helium-macos-0.22.4.1.tar.gz',
     '0c6e626d24851d25b425fc0dd87bc884ad5e5fc2d768597ac27cd03f0983d5e3'),
)
SOURCE_ARCHIVE = 'ArdiaCore-659b17962c65-source.tar.xz'
ARCHIVE_PREFIX = 'ardia-engine-source-engine-659b17962c65'
PGO = 'chrome-mac-arm-8127-1794355046-b82a3291b4e601ca7bb3204990dee47813d1054d-a059438ae17f35f9bd8a169ce1d97ef2ed8d5029.profdata'
# The pinned Chromium hook automatically decodes the publisher's GCS object.
# The decoded pins were measured from an independently verified response for this generation.
PGO_GENERATION = '1794357178183958'
PGO_STORED_BYTES = 89_985_444
PGO_STORED_MD5 = '771e4d90e4580456898ddf9a03252205'
PGO_STORED_SHA256 = 'edd6ba4facde2cf6944d7ed4a7f7851d370b0ebaed131f7f1a70816bf7260cf9'
PGO_DECODED_BYTES = 318_905_408
PGO_DECODED_SHA256 = '7e57c60838e577ccf1e27993bfc320844892b1f990499342d36a22471b34ce2c'
PATCHES = ('alcove-safe-storage-namespace.patch', 'extension-grant-eligibility.patch', 'pre-start-engine-identity.patch')
HELIUM_BEHAVIOR_PAGE = 'chrome/browser/resources/settings/appearance_page/appearance_behavior_page.html'
HELIUM_BEHAVIOR_PATCH_SHA256 = '265e8daea7621ef87e6c1f6cbbbc3878b375a00c74f3c88fce22946ca3105dfd'
HELIUM_BEHAVIOR_BASE_SHA256 = '2e7f77bcd273dd96351560829bd1403b32e2156fbf27d767e245f463ef22f7ff'
HELIUM_BEHAVIOR_POST_SHA256 = '235a0ff6aac05ca4adf4166d41ecace5361aefe9dee86bd04b25f3c306fc2a84'
GIB = 1 << 30
INITIAL_FREE = 64 * GIB
DISK_RESERVE = 4 * GIB
DEADLINE_SECONDS = 345 * 60
MAX_FRAMEWORK_BYTES = 300_000_000
# The complete pinned Git archive includes upstream site media (151,839,784
# bytes compressed). Keep the same bound in the producer and both verifiers.
MAX_DERIVED_SOURCE_BYTES = 160_000_000
MAX_STAGE_LOG = 512 * 1024
XCODE = '/Applications/Xcode_26.5.app/Contents/Developer'
GIT = '/usr/bin/git'


def framework_archive_command(archive, directory, name):
    # bsdtar can still add AppleDouble files with --no-xattrs/--no-acls.
    # Keep the portable archive identical to the reviewed file inventory.
    return ('/usr/bin/tar', '--no-xattrs', '--no-acls', '--no-mac-metadata',
            '--options', 'xz:compression-level=1', '-cJf', archive, '-C', directory, name)


class BuildError(RuntimeError):
    pass


def require(condition, reason):
    if not condition:
        raise BuildError(reason)


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def write_json(path, value):
    partial = path.with_suffix('.tmp')
    partial.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')
    partial.replace(path)


def qualification(observed):
    return (observed.get('actions') == 'true' and observed.get('event') == 'workflow_dispatch'
            and observed.get('runner') == 'github-hosted' and observed.get('system') == 'Darwin'
            and observed.get('architecture') == 'arm64' and re.fullmatch(r'26(?:\.\d+)*', observed.get('macOS',''))
            and observed.get('sdk') == '26.5' and observed.get('xcode','').splitlines()[:1] == ['Xcode 26.5'])


def controlled_environment(source):
    # Keep runtime paths, including the runner's own home, without forwarding
    # Actions or proxy credentials into Git, dependency hooks, or tool wrappers.
    env = {key: source[key] for key in ('PATH','HOME','USER','LOGNAME','TMPDIR') if key in source}
    env.update(DEVELOPER_DIR=XCODE, LC_ALL='C', PYTHONDONTWRITEBYTECODE='1',
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1', GIT_TERMINAL_PROMPT='0',
               DEPOT_TOOLS_UPDATE='0', DEPOT_TOOLS_METRICS='0', GCLIENT_METRICS='0')
    return env


def siso_installation(inventory):
    name = 'build/siso/mac-arm64'
    siso = [package for folder,packages in inventory['result'].items() for package in packages
            if folder.rstrip('/')=='src/third_party/siso/cipd' and package.get('package')==name]
    require(len(siso)==1 and siso[0].get('pin')=={'package':name,'instance_id':SISO_INSTANCE},
            'Installed Siso instance differs from the frozen Ardia resolution')
    return siso[0]


def package_manifest(repo):
    data = (repo/'scripts/chromium-preview-inputs.json').read_bytes()
    lock = json.loads((repo/'engine/alcove/source-lock.json').read_bytes())
    require(hashlib.sha256(data).hexdigest()==lock['previewInputManifestSHA256'], 'Preview input manifest differs from source lock')
    manifest = json.loads(data)
    require(manifest['engineSource']==lock['upstreamCommit']==ARDIA_COMMIT
            and manifest['engineVersion']==lock['chromiumVersion']==CHROMIUM, 'Unexpected engine source inputs')
    require(set(lock['patches'])==set(PATCHES), 'Unexpected outer patch inputs')
    return manifest, lock


def helium_inputs(outer, directory):
    expected = {item[4]: item for item in HELIUM}
    with tarfile.open(outer, 'r:xz') as archive:
        entries = archive.getmembers()
        allowed = {ARCHIVE_PREFIX, f'{ARCHIVE_PREFIX}/README.txt',
                   *(f'{ARCHIVE_PREFIX}/{name}' for name in expected)}
        require(len(entries)==len(allowed) and {member.name for member in entries}==allowed,
                'Unexpected corresponding-source archive inventory')
        for member in entries:
            if member.name == ARCHIVE_PREFIX:
                require(member.isdir(), 'Corresponding-source outer directory is not a directory')
                continue
            require(member.isreg() and 0 < member.size <= 5 * 1024 * 1024, 'Invalid corresponding-source member')
            name = member.name.split('/')[-1]
            if name not in expected:
                continue
            data = archive.extractfile(member).read()
            require(hashlib.sha256(data).hexdigest()==expected[name][5], 'Helium archive hash mismatch: ' + name)
            (directory/name).write_bytes(data)


class Builder:
    def __init__(self, root, evidence, phase):
        self.root = root
        self.evidence = evidence
        self.phase = phase
        self.build = root/'chromium'
        self.ardia = root/'ardia'
        self.checkout = self.build/'chromium_git/chromium'
        self.src = self.checkout/'src'
        self.depot = self.build/'depot_tools'
        self.out = self.src/'out/Release_GN_arm64'
        self.env = controlled_environment(os.environ)
        self.env.update(TMPDIR=str(root/'tmp'), XDG_CACHE_HOME=str(root/'cache'))
        self.start = time.monotonic()
        self.record = {
            'schema':1, 'phase':phase, 'status':'preflight', 'source':os.environ.get('GITHUB_SHA'),
            'operationalBudget':{'initialFreeBytes':INITIAL_FREE,'remainingReserveBytes':DISK_RESERVE,
                                 'deadlineSeconds':DEADLINE_SECONDS},
            'steps':[], 'scope':'Derived framework compilation and linking. No engine execution or release signing.',
        }
        for directory in (self.build, self.checkout, root/'tmp', root/'cache', root/'locks'):
            directory.mkdir(parents=True, exist_ok=True)
        self.save()

    def save(self):
        write_json(self.evidence/'build.json', self.record)

    def quick(self, *args, cwd=None, stdin=None):
        result = subprocess.run(args, cwd=cwd, input=stdin, capture_output=True, env=self.env,
                                check=False, timeout=45)
        require(result.returncode==0, f'{Path(args[0]).name} exited {result.returncode}: ' +
                result.stderr.decode('utf-8', errors='replace')[-2048:])
        return result.stdout.decode('utf-8', errors='replace').strip()

    def resources(self):
        return {'elapsedSeconds':round(time.monotonic()-self.start,2),
                'freeBytes':shutil.disk_usage(self.root).free}

    def validate_budget(self):
        usage = self.resources()
        require(usage['elapsedSeconds']<DEADLINE_SECONDS, 'Owned build reached its internal wall deadline')
        require(usage['freeBytes']>=DISK_RESERVE, 'Build workspace reached the operational disk reserve')

    @staticmethod
    def terminate(process):
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            return
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            pass
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait(timeout=10)

    def run(self, name, args, cwd=None, locked=False, timeout=None):
        args = list(map(str,args))
        if locked:
            args = [str(self.ardia/'scripts/agent/locked'),'chromium','--wait','10','--',*args]
        self.validate_budget()
        log_name = name+'.log'
        entry = {'stage':name,'command':args,'started':self.resources(),'log':log_name}
        self.record['status'] = name
        self.record['steps'].append(entry)
        self.save()
        print(f'{name}: {entry["started"]}',flush=True)
        tail = bytearray()
        # Keep the pinned wrapper's startup/tool choices when many hours of
        # compiler progress subsequently roll beyond the retained log tail.
        prefix = bytearray() if name=='05-build-framework' else None
        prefix_limit = 64 * 1024
        total = 0
        process = None
        try:
            process = subprocess.Popen(args,cwd=cwd,env=self.env,stdin=subprocess.DEVNULL,
                                      stdout=subprocess.PIPE,stderr=subprocess.STDOUT,start_new_session=True)
            with selectors.DefaultSelector() as reader:
                reader.register(process.stdout,selectors.EVENT_READ)
                step_start = last_report = time.monotonic()
                while reader.get_map():
                    for key,_ in reader.select(timeout=2):
                        data = os.read(key.fd,65536)
                        if not data:
                            reader.unregister(key.fileobj)
                            continue
                        total += len(data)
                        if prefix is not None and len(prefix) < prefix_limit:
                            prefix.extend(data[:prefix_limit-len(prefix)])
                        tail.extend(data)
                        if len(tail)>MAX_STAGE_LOG:
                            del tail[:-MAX_STAGE_LOG]
                    now = time.monotonic()
                    if timeout is not None:
                        require(now-step_start < timeout, f'{name} exceeded its {timeout}s stage timeout')
                    if now-last_report >= 30:
                        self.validate_budget()
                        entry['lastProgress'] = self.resources() | {'logBytesSeen':total}
                        (self.evidence/log_name).write_bytes(tail)
                        self.save()
                        if name == '05-build-framework':
                            print(f'{name}: {entry["lastProgress"]}',flush=True)
                        last_report = now
            entry['exit'] = process.wait(timeout=10)
            self.validate_budget()
            require(entry['exit']==0, f'{name} exited {entry["exit"]}')
        except (BuildError,OSError,subprocess.SubprocessError) as error:
            entry['failure'] = str(error)
            if process is not None and (process.poll() is None or 'exit' not in entry):
                self.terminate(process)
                entry['exit'] = process.returncode
            raise
        finally:
            if process is not None:
                process.stdout.close()
            entry.update(finished=self.resources(),logBytesSeen=total,retainedLogBytes=len(tail))
            if prefix:
                prefix_name = name+'-start.log'
                (self.evidence/prefix_name).write_bytes(prefix)
                entry.update(startLog=prefix_name,retainedStartLogBytes=len(prefix))
            (self.evidence/log_name).write_bytes(tail)
            self.save()

    def preflight(self):
        runtime = {
            'actions':os.environ.get('GITHUB_ACTIONS'),'event':os.environ.get('GITHUB_EVENT_NAME'),
            'runner':os.environ.get('RUNNER_ENVIRONMENT'),'system':platform.system(),
            'architecture':platform.machine(),
        }
        require(runtime['actions']=='true' and runtime['event']=='workflow_dispatch'
                and runtime['runner']=='github-hosted' and runtime['system']=='Darwin'
                and runtime['architecture']=='arm64', 'This build requires manually dispatched hosted ARM64 macOS Actions')
        runtime.update(macOS=self.quick('/usr/bin/sw_vers','-productVersion'),
                       sdk=self.quick('/usr/bin/xcrun','--sdk','macosx','--show-sdk-version'),
                       sdkPath=self.quick('/usr/bin/xcrun','--sdk','macosx','--show-sdk-path'),
                       xcode=self.quick('/usr/bin/xcodebuild','-version'),
                       git=self.quick(GIT,'--version'),python=sys.version)
        self.record['runtime'] = runtime
        require(qualification(runtime), 'The runner must use macOS 26 and Xcode/macOS SDK 26.5')
        volume = self.quick('/bin/df','-P',str(self.root)).splitlines()[-1].split(None,5)
        require(len(volume)==6 and volume[5].startswith('/'), 'Cannot determine build workspace filesystem')
        filesystem = plistlib.loads(self.quick('/usr/sbin/diskutil','info','-plist',volume[5]).encode()).get('FilesystemType')
        disk = shutil.disk_usage(self.root)
        memory = int(self.quick('/usr/sbin/sysctl','-n','hw.memsize'))
        cpus = int(self.quick('/usr/sbin/sysctl','-n','hw.ncpu'))
        # The untouched Ardia wrapper computes this exact cap at invocation.
        local_jobs = max(2,min(cpus,(memory // GIB)*10//25))
        self.record['initialResources'] = {'totalBytes':disk.total,'freeBytes':disk.free,'filesystem':filesystem,
                                         'memoryBytes':memory,'cpuCount':cpus,
                                         'wrapperLocalJobs':local_jobs,'wrapperMaxInFlightSteps':local_jobs*2,
                                         'scratchDevice':self.root.stat().st_dev, 'checkoutDevice':REPOSITORY.stat().st_dev}
        require(filesystem=='apfs', 'The hosted build workspace must be on APFS')
        require(disk.free>=INITIAL_FREE, 'Insufficient disk for our 64 GiB fresh-build operational budget')
        require(local_jobs==2, 'This hosted configuration expects the pinned wrapper to select two local jobs')
        self.save()
        metal = self.root/'owned-metal'
        metal.mkdir()
        (metal/'shader.metal').write_text('#include <metal_stdlib>\nusing namespace metal;\n'
            'kernel void alcove_preflight(device uint *p [[buffer(0)]], uint n [[thread_position_in_grid]]) { if (n==0) p[0]=1; }\n')
        self.run('preflight-angle-metal',('/usr/bin/xcrun','--sdk','macosx','metal','-c',
                 '--std=macos-metal2.1','-mmacosx-version-min=10.14','shader.metal','-o','shader.air'),cwd=metal,timeout=45)
        self.run('preflight-angle-metallib',('/usr/bin/xcrun','--sdk','macosx','metallib','shader.air','-o','shader.metallib'),cwd=metal,timeout=45)
        library = metal/'shader.metallib'
        with library.open('rb') as output:
            require(output.read(4)==b'MTLB', 'Owned Metal probe did not link a Metal library')
        self.retain(library,self.evidence/'angle-metal-probe.metallib',1 << 20)
        self.record['metalProbe'] = {'file':'angle-metal-probe.metallib','bytes':library.stat().st_size,
                                    'sha256':digest(library)}
        self.save()

    def checkout_at(self, name, directory, url, commit, ref=None):
        directory.mkdir()
        self.quick(GIT,'init','-q',str(directory))
        self.quick(GIT,'remote','add','origin',url,cwd=directory)
        self.run(f'fetch-{name}',(GIT,'fetch','--depth=1','--no-tags','origin',ref or commit),cwd=directory)
        require(self.quick(GIT,'rev-parse','FETCH_HEAD^{commit}',cwd=directory)==commit,
                f'{name} fetched a different commit from its locked identity')
        self.run(f'checkout-{name}',(GIT,'checkout','--detach','-q',commit),cwd=directory)
        require(self.quick(GIT,'rev-parse','HEAD',cwd=directory)==commit
                and not self.quick(GIT,'status','--porcelain',cwd=directory), f'{name} is not the required clean checkout')
        self.record.setdefault('checkouts',{})[name] = {
            'url':url,'commit':commit,'tree':self.quick(GIT,'rev-parse','HEAD^{tree}',cwd=directory)}
        self.save()

    def acquire(self, manifest):
        entries = [item for item in manifest['inputs'] if item['path']==SOURCE_ARCHIVE]
        require(len(entries)==1, 'Missing locked Ardia corresponding-source bundle')
        entry = entries[0]
        expected_url = f'https://github.com/ardia-browser/ardia/releases/download/engine-659b17962c65/{SOURCE_ARCHIVE}'
        require(entry['url']==expected_url and entry['bytes']==6787708 and
                entry['sha256']=='ee86fbeae4675d8399547df895b152e4e4d90bb755b9d06b256a77b5bc49be45',
                'Unexpected corresponding-source archive identity')
        archive = self.root/SOURCE_ARCHIVE
        self.run('fetch-corresponding-source',('/usr/bin/curl','--disable','--fail','--location','--silent','--show-error',
                 '--proto','=https','--proto-redir','=https','--max-redirs','5','--max-time','180','--max-filesize',
                 str(entry['bytes']),'--output',archive,entry['url']))
        require(archive.stat().st_size==entry['bytes'] and digest(archive)==entry['sha256'],
                'Downloaded corresponding source differs from its retained input pin')
        helium_inputs(archive,self.root)
        self.record['correspondingSourceInput'] = entry
        self.record['heliumArchives'] = {}
        for directory,url,tag,commit,archive_name,checksum in HELIUM:
            with gzip.open(self.root/archive_name,'rb') as compressed:
                header = compressed.read(4096)
            require(self.quick(GIT,'get-tar-commit-id',stdin=header)==commit,
                    'Helium Git archive commit differs from its checkout pin')
            self.record['heliumArchives'][directory] = {'file':archive_name,'sha256':checksum,'gitCommit':commit}
            self.checkout_at(directory,self.build/directory,url,commit,'refs/tags/'+tag)
        self.checkout_at('ardia',self.ardia,'https://github.com/ardia-browser/ardia.git',ARDIA_COMMIT)
        self.checkout_at('depot-tools',self.depot,
                         'https://chromium.googlesource.com/chromium/tools/depot_tools.git',DEPOT_COMMIT)
        require(self.record['checkouts']['depot-tools']['tree']==DEPOT_TREE,'Unexpected depot_tools tree')
        self.checkout_at('chromium',self.src,CHROMIUM_URL,CHROMIUM_COMMIT,'refs/tags/'+CHROMIUM)
        require(digest(self.src/'DEPS')==DEPS_SHA,'Unexpected Chromium dependency specification')
        self.env.update(AC_CHROMIUM_BUILD=str(self.build), CHROMIUM_SRC=str(self.src), AC_REPO=str(self.ardia),
                        AC_LOCK_ROOT=str(self.root/'locks'), AC_SERIES_BASE=str(self.build/'series-base'),
                        AC_TARGET_OS='mac', AC_TARGET_CPU='arm64')
        self.env['PATH'] = str(self.depot)+os.pathsep+self.env.get('PATH',os.defpath)

    def patch(self, lock):
        self.run('verify-locked-outer-source',(sys.executable,REPOSITORY/'scripts/check-engine-source.py',
                                              '--source-tree',self.ardia))
        key_tool = self.ardia/'engine/engine-key.py'
        initial_key = self.quick(sys.executable,str(key_tool),'--platform','macos',ARDIA_COMMIT,cwd=self.ardia)
        expected = {}
        for name in PATCHES:
            path = REPOSITORY/'engine/alcove/patches'/name
            record = lock['patches'][name]
            require(path.stat().st_size==record['bytes'] and digest(path)==record['sha256'], 'Outer patch digest mismatch')
            self.run('apply-'+path.stem,(GIT,'apply','--whitespace=error',path),cwd=self.ardia)
            for relative,expected_digest in record['postimages'].items():
                require(digest(self.ardia/relative)==expected_digest,'Reconstructed postimage differs: '+relative)
            expected.update(record['postimages'])
        self.quick(GIT,'add','--',*sorted(expected),cwd=self.ardia)
        actual_paths = set(self.quick(GIT,'diff','--cached','--name-only',cwd=self.ardia).splitlines())
        require(actual_paths==set(expected),'Derived checkout includes changes outside the outer patch lock')
        fixed_date = self.quick(GIT,'show','-s','--format=%cI',ARDIA_COMMIT,cwd=self.ardia)
        self.run('commit-derived-source',('/usr/bin/env','GIT_AUTHOR_DATE='+fixed_date,'GIT_COMMITTER_DATE='+fixed_date,
                 GIT,'-c','user.name=Alcove Engine Source','-c','user.email=engine-source@invalid',
                 'commit','--no-gpg-sign','--no-verify','-m','Apply locked Alcove engine source patches'),cwd=self.ardia)
        derived = self.quick(GIT,'rev-parse','HEAD',cwd=self.ardia)
        key = self.quick(sys.executable,str(key_tool),'--platform','macos',derived,cwd=self.ardia)
        require(re.fullmatch(r'[0-9a-f]+',key) and re.fullmatch(r'[0-9a-f]+',initial_key)
                and key!=initial_key and not self.quick(GIT,'status','--porcelain',cwd=self.ardia),
                'Expected a clean, separately keyed derived source commit')
        self.record['derivedSource'] = {'commit':derived,'tree':self.quick(GIT,'rev-parse','HEAD^{tree}',cwd=self.ardia),
                                        'baseEngineKey':initial_key,'engineKey':key,'patchPostimages':expected,
                                        'sourceLockSHA256':digest(REPOSITORY/'engine/alcove/source-lock.json')}
        self.save()

    def retain(self, path, destination, limit=2*1024*1024):
        require(path.is_file() and 0<path.stat().st_size<=limit, f'Missing or oversized evidence: {path.name}')
        shutil.copyfile(path,destination)

    def check_depot_checkout(self):
        require(self.quick(GIT,'rev-parse','HEAD',cwd=self.depot)==DEPOT_COMMIT and
                self.quick(GIT,'rev-parse','HEAD^{tree}',cwd=self.depot)==DEPOT_TREE and
                not self.quick(GIT,'status','--porcelain','--untracked-files=no',cwd=self.depot),
                'depot_tools checkout updated or changed during dependency provisioning')

    def bootstrap_depot_python(self):
        # With DEPOT_TOOLS_UPDATE=0, gclient provisions vpython3 but does not
        # initialize the separate python-bin launcher used by gn and autoninja.
        self.record['status'] = '01-bootstrap-depot-python'
        self.check_depot_checkout()
        inputs = {name: digest(self.depot/name) for name in DEPOT_BOOTSTRAP_INPUTS}
        require(inputs==DEPOT_BOOTSTRAP_INPUTS, 'Pinned depot_tools Python input differs')
        bootstrap = self.depot/DEPOT_PYTHON_BOOTSTRAP
        marker = self.depot/'python3_bin_reldir.txt'
        require(not bootstrap.exists() and not bootstrap.is_symlink() and not marker.exists() and not marker.is_symlink(),
                'Require a fresh owned depot_tools Python installation')
        expected = {'package': DEPOT_PYTHON_PACKAGE, 'instance_id': DEPOT_PYTHON_INSTANCE}
        relative = Path(DEPOT_PYTHON_BOOTSTRAP)/'python3/bin'
        proof = {'expectedPackage': expected, 'inputSHA256': inputs, 'expectedMarker': relative.as_posix(),
                 'expectedCIPDClientSHA256': DEPOT_CIPD_ARM_SHA256}
        self.record['depotPython'] = proof
        self.save()

        cipd = self.depot/'cipd'
        # Follow the pinned bootstrap_python3 package install without its
        # bootstrap.py cleanup of retired caches outside this checkout.
        self.run('01-bootstrap-depot-python',(cipd,'ensure','-log-level','warning',
                 '-ensure-file','bootstrap/manifest.txt','-root',bootstrap),
                 cwd=self.depot,locked=True,timeout=600)
        client = self.depot/'.cipd_client'
        proof['observedCIPDClientSHA256'] = digest(client) if client.is_file() and not client.is_symlink() else None
        self.save()
        require(proof['observedCIPDClientSHA256']==DEPOT_CIPD_ARM_SHA256, 'Depot Python CIPD client differs from its ARM64 pin')

        inventory = self.evidence/'depot-python-installed.json'
        self.run('01-query-depot-python-pin',(cipd,'installed','-root',bootstrap,'-json-output',inventory),
                 cwd=self.depot,locked=True,timeout=45)
        require(0<inventory.stat().st_size<=64*1024, 'Invalid depot Python CIPD inventory size')
        packages = [row for package_set in json.loads(inventory.read_text())['result'].values() for row in package_set]
        proof['observedPackage'] = packages[0] if len(packages)==1 else packages
        self.save()
        require(packages==[{'package': DEPOT_PYTHON_PACKAGE, 'pin': expected}],
                'Unexpected installed Python package or CIPD instance')
        interpreter = (self.depot/relative/'python3').resolve(strict=True)
        require(bootstrap.resolve(strict=True)==bootstrap and interpreter.is_relative_to(bootstrap)
                and interpreter.is_file() and interpreter.stat().st_uid==os.geteuid() and os.access(interpreter,os.X_OK),
                'Depot Python interpreter is outside its owned CIPD directory or is unusable')
        self.check_depot_checkout()
        # Match the upstream marker precisely, after the pinned interpreter
        # exists. Exclusive creation preserves any unexpected entry for review.
        with marker.open('x',encoding='utf-8') as stream:
            stream.write(relative.as_posix())
        proof.update(marker=marker.read_text(), markerSHA256=digest(marker), interpreterSHA256=digest(interpreter))
        self.save()
        probe = ('import json, pathlib, platform, sys; '
                 'print(json.dumps(dict(executable=str(pathlib.Path(sys.executable).resolve()), '
                 'architecture=platform.machine(), version=list(sys.version_info[:3]))))')
        actual = json.loads(self.quick(str(self.depot/'python-bin/python3'),'-c',probe,cwd=self.depot))
        proof['launcher'] = actual
        self.save()
        require(actual=={'executable': str(interpreter), 'architecture': 'arm64', 'version': [3,11,8]},
                'Depot Python launcher did not use the approved ARM64 interpreter')

    def sync(self):
        # Fresh-tree equivalent of Ardia 01-sync.sh. Preserve its hook order and
        # custom variables, except freeze the source ref and resolved Siso
        # instance and use a smaller sync fan-out on this hosted runner.
        gclient = self.depot/'gclient'
        configuration = (
            "solutions = [{'managed': False, 'name': 'src',\n"
            f"  'url': '{CHROMIUM_URL}@{CHROMIUM_COMMIT}',\n"
            "  'custom_vars': {'checkout_pgo_profiles': True, 'source_tarball': False, "
            f"'siso_version': '{SISO_INSTANCE}'}},\n"
            "  'custom_deps': {}, 'deps_file': 'DEPS', 'safesync_url': ''}]\n"
            "target_os = ['mac']\ntarget_cpu = ['arm64']\n"
        )
        (self.checkout/'.gclient').write_text(configuration)
        (self.evidence/'gclient-config.txt').write_text(configuration)
        self.record['sync'] = {'driver':'Fresh-tree adaptation of pinned 01-sync.sh',
                              'chromiumDEPS':DEPS_SHA,'chromiumDefaultSiso':'odWdRy-d8MF0eSxwgST3a2BEZhc7qTa2O98jxeF6-ygC',
                              'selectedArdiaSiso':SISO_INSTANCE,'fanout':2,
                              'selectedSisoSource':'9d159666ea23926a09173bdeeae74fc66fbfa2e4'}
        self.save()
        self.run('01-sync-dependencies',(gclient,'sync','--no-history','--nohooks','--reset','--force','-D','-j','2'),
                 cwd=self.checkout,locked=True)
        self.check_chromium_source()
        self.run('01-run-hooks',(gclient,'runhooks'),cwd=self.checkout,locked=True)
        self.check_chromium_source()
        self.check_depot_checkout()

        deps = self.root/'dependency-revisions.json'
        self.run('01-resolve-actual-dependencies',(gclient,'revinfo','--actual','--output-json',deps),
                 cwd=self.checkout,locked=True)
        self.retain(deps,self.evidence/'dependency-revisions.json')
        cipd = self.depot/'cipd'
        installed = self.root/'cipd-installed.json'
        self.run('01-query-installed-cipd',(cipd,'installed','-root',self.checkout,'-json-output',installed),
                 cwd=self.checkout,locked=True)
        self.retain(installed,self.evidence/'cipd-installed.json')
        siso = siso_installation(json.loads(installed.read_text()))
        clang = self.src/'third_party/llvm-build/Release+Asserts/bin/clang'
        self.record['installedBuildTools'] = {
            'siso':siso, 'clangVersion':self.quick(str(clang),'--version'),'clangSHA256':digest(clang),
        }
        profile_file = self.src/'chrome/build/mac-arm.pgo.txt'
        marker = profile_file.read_text().strip() if profile_file.is_file() else None
        profile = self.src/'chrome/build/pgo_profiles'/PGO
        expected = {'bytes': PGO_DECODED_BYTES, 'sha256': PGO_DECODED_SHA256}
        observed = {'bytes': profile.stat().st_size, 'sha256': digest(profile)} if profile.is_file() else None
        self.record['armPGO'] = {
            'filename': PGO,
            'marker': {'expected': PGO, 'observed': marker},
            'publisherObjectReference': {
                'url': f'https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/{PGO}?generation={PGO_GENERATION}',
                'generation': PGO_GENERATION,
                'storedEncoding': 'gzip',
                'storedBytes': PGO_STORED_BYTES,
                'storedMD5': PGO_STORED_MD5,
                'storedSHA256': PGO_STORED_SHA256,
                'verifiedInThisRun': False,
            },
            'decodedCompilerInput': {'expected': expected, 'observed': observed},
        }
        self.save()
        require(marker==PGO, 'ARM profiling input marker differs from the pinned target')
        require(observed==expected, 'ARM PGO decoded compiler input differs from the pinned size or SHA-256')

    def check_chromium_source(self):
        require(self.quick(GIT,'rev-parse','HEAD',cwd=self.src)==CHROMIUM_COMMIT
                and digest(self.src/'DEPS')==DEPS_SHA, 'Chromium source or its DEPS changed during provisioning')

    def ensure_helium_behavior_patch(self):
        # The pinned series live apply can mistake this deletion-only patch for
        # an applied patch when BSD patch's fuzzy reverse probe succeeds. Repair
        # only the authenticated file before the full ordered-series check.
        patch = self.ardia/'engine/patches/chromium-helium-behavior-switches-off.patch'
        page = self.src/HELIUM_BEHAVIOR_PAGE
        captured = self.build/'series-base'/HELIUM_BEHAVIOR_PAGE
        inputs = {'patchSHA256': patch, 'capturedSHA256': captured, 'beforeSHA256': page}
        proof = {key: digest(path) if path.is_file() and not path.is_symlink() else None
                 for key,path in inputs.items()}
        proof.update(path=HELIUM_BEHAVIOR_PAGE, afterSHA256=proof['beforeSHA256'], mode='refused')
        self.record['heliumBehaviorPatch'] = proof
        self.save()
        require(proof['patchSHA256']==HELIUM_BEHAVIOR_PATCH_SHA256, 'Unexpected Helium behavior patch bytes')
        require(proof['capturedSHA256']==HELIUM_BEHAVIOR_BASE_SHA256, 'Unexpected Helium behavior capture bytes')
        require(proof['beforeSHA256'] in (HELIUM_BEHAVIOR_BASE_SHA256,HELIUM_BEHAVIOR_POST_SHA256),
                'Unexpected live Helium behavior page')
        if proof['beforeSHA256']==HELIUM_BEHAVIOR_BASE_SHA256:
            self.run('04-ensure-helium-behavior-patch',(GIT,'apply','--whitespace=error',patch),
                     cwd=self.src,locked=True)
            proof['afterSHA256'] = digest(page)
            self.save()
            require(proof['afterSHA256']==HELIUM_BEHAVIOR_POST_SHA256, 'Unexpected Helium behavior patch postimage')
            proof['mode'] = 'strict-forward'
        else:
            proof['mode'] = 'already-correct'
        self.save()

    def generate(self):
        build_scripts = self.ardia/'engine/patches/build'
        scripts = self.ardia/'scripts/engine'
        self.run('03-helium',(sys.executable,scripts/'run-step3.py','--apply','--tree',self.src,
                 '--helium',self.build/'helium','--helium-macos',self.build/'helium-macos',
                 '--platform','mac','--cpu','arm64','--work',self.build/'helium-staging',
                 '--domsub-cache',self.build/'helium-domain-cache.tar.gz','--report',self.root/'helium-report.json'),locked=True)
        self.retain(self.root/'helium-report.json',self.evidence/'helium-report.json')
        self.retain(self.src.parent/'.ardia-step3-src.json',self.evidence/'helium-stamp.json')
        self.run('capture-post-helium-base',(sys.executable,scripts/'run-capture.py',
                 '--platform','mac','--cpu','arm64'),locked=True)
        self.retain(self.build/'series-base/.ardia-capture.json',self.evidence/'helium-capture.json')
        self.run('04-apply-ordered-series',(build_scripts/'04-series.sh','--apply'),locked=True)
        self.ensure_helium_behavior_patch()
        self.run('04-check-ordered-series',(sys.executable,self.ardia/'engine/patches/series.py','check',
                 '--platform','mac','--cpu','arm64'),locked=True)
        for layer in ('chromium','ardiacore'):
            self.run('04-check-'+layer+'-layer',(self.ardia/'engine'/layer/'apply.sh','--check'),locked=True)
        self.run('02-generate-release-gn',(build_scripts/'02-gn-args.sh','--apply'),locked=True)
        self.retain(self.out/'args.gn',self.evidence/'args.gn',65536)
        exact = {'is_official_build':'true','chrome_pgo_phase':'2','target_cpu':'"arm64"','target_os':'"mac"',
                 'is_chrome_branded':'false','use_thin_lto':'true','use_siso':'true',
                 'use_remoteexec':'false'}
        actual = {}
        for name,value in exact.items():
            report = self.quick(str(self.depot/'gn'),'args',str(self.out),'--list='+name,'--short',cwd=self.src)
            actual[name] = report
            self.record['effectiveGNArguments'] = actual
            self.save()
            require(re.search(rf'^\s*{name}\s*=\s*{re.escape(value)}\s*$',report,re.M),
                    f'Effective GN value does not match required release/local mode: {name}')
        # Chromium's declaring value for use_system_xcode is an empty string.
        # Its mac build override then calls this exact selection helper.
        system_xcode = self.quick(sys.executable,str(self.src/'build/mac/should_use_hermetic_xcode.py'),
                                  'mac',cwd=self.src)
        require(system_xcode=='0','Chromium selected a hermetic Xcode toolchain')
        self.record['xcodeSelection'] = {'hermeticToolchainSelector':system_xcode,
                                         'systemDeveloperDirectory':self.env['DEVELOPER_DIR']}
        siso_environment = self.src/'build/config/siso/.sisoenv'
        require(siso_environment.is_file(),'Siso configuration missing after pinned Chromium hooks')
        # Capture the configuration identity without publishing service settings.
        self.record['sisoEnvironmentSHA256'] = digest(siso_environment)
        self.record['status'] = 'generated'
        self.save()

    def compile_framework(self):
        # Step 02 produced out/Release_GN_arm64. Use the authenticated wrapper
        # to regenerate/check its layers and offline page with its own Siso
        # and Python multiprocessing caps, instead of bare stock step 05.
        worker_cap = self.ardia/'scripts/agent/python-worker-cap'
        require((worker_cap/'sitecustomize.py').is_file(),'Pinned Python worker cap is missing')
        self.record['buildWorkerPolicy'] = {'wrapperSHA256':digest(self.ardia/'scripts/agent/engine-build'),
            'pythonWorkerCapSHA256':digest(worker_cap/'sitecustomize.py')}
        self.save()
        self.env['NINJA_SUMMARIZE_BUILD'] = '1'
        self.run('05-build-framework',(self.ardia/'scripts/agent/engine-build',
                 '--wait','10','chrome_framework'),cwd=self.ardia)
        siso_used = (self.out/'.siso_deps').is_file()
        self.record['buildWorkerPolicy']['sisoDependenciesPresent'] = siso_used
        self.save()
        require(siso_used, 'The framework compile did not retain Siso dependency state')

    def archive(self):
        framework = self.out/'Chromium Framework.framework'
        versioned = framework/'Versions'/CHROMIUM
        image = versioned/'Chromium Framework'
        require(image.is_file() and not image.is_symlink() and
                (framework/'Chromium Framework').resolve()==image,
                'Expected versioned framework binary/layout was not produced')
        archs = self.quick('/usr/bin/xcrun','lipo','-archs',str(image))
        require(archs=='arm64', 'Linked framework must contain only the selected ARM64 architecture')
        exports = self.quick('/usr/bin/xcrun','dyld_info','-exports',str(image))
        names = ('_ac_engine_read_identity_v1','_ac_engine_set_event_sink','_ac_extensions_list',
                 '_ArdiaCoreMain','_OBJC_CLASS_$_ArdiaCoreEngine')
        require(all(re.search(r'(?<!\w)'+re.escape(name)+r'(?!\w)',exports) for name in names),
                'Linked framework lacks a required public engine export')
        export_lines = [line for line in exports.splitlines() if any(name in line for name in names)]
        (self.evidence/'selected-exports.txt').write_text('\n'.join(export_lines)+'\n')
        signature = subprocess.run(['/usr/bin/codesign','-d','--verbose=4',str(image)],
                                   capture_output=True,env=self.env,timeout=15,check=False)
        signature_report = signature.stderr.decode('utf-8',errors='replace')[-4096:]
        (self.evidence/'linked-image-signature.txt').write_text(signature_report+'\n')
        self.record['image'] = {'architecture':archs,'bytes':image.stat().st_size,'sha256':digest(image),
                                'exports':list(names),'signatureInspectionExit':signature.returncode,
                                'signatureEvidence':'linked-image-signature.txt'}
        self.save()

        bundle = self.root/'validated-bundle'
        bundle.mkdir()
        headers = {
            'ArdiaCore.h': (self.src/'ardia/core/public/ArdiaCore.h', self.ardia/'engine/ardiacore/src/ardia/core/public/ArdiaCore.h'),
            'ac_engine.h': (self.src/'chrome/browser/ardia/public/ac_engine.h', self.ardia/'engine/chromium/src/chrome/browser/ardia/public/ac_engine.h'),
        }
        header_hashes = {}
        for name,(built_source,derived_source) in headers.items():
            header_hashes[name] = digest(built_source)
            require(header_hashes[name]==digest(derived_source), 'Compiled public header differs from the derived layer')
            self.retain(built_source,bundle/name,512*1024)

        # Do not publish framework links that resolve outside the owned output.
        inventory = {}
        canonical = framework.resolve()
        require(not framework.is_symlink() and canonical==framework,'Framework escapes its owned output directory')
        for path in sorted(framework.rglob('*')):
            relative = path.relative_to(framework).as_posix()
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                target = os.readlink(path)
                require(not Path(target).is_absolute() and path.resolve(strict=True).is_relative_to(canonical),
                        'Framework contains an external link: '+relative)
                inventory[relative] = {'link':target}
            elif stat.S_ISREG(mode):
                inventory[relative] = {'bytes':path.stat().st_size,'sha256':digest(path)}
            else:
                require(stat.S_ISDIR(mode), 'Unsupported framework member: '+relative)
        write_json(bundle/'framework-inventory.json',inventory)
        archive = self.root/'derived-framework.tar.xz'
        self.run('package-derived-framework', framework_archive_command(archive, self.out, framework.name))
        require(0<archive.stat().st_size<=MAX_FRAMEWORK_BYTES, 'Framework archive exceeds the publication cap')
        self.record['publishedArchive'] = {'file':archive.name,'bytes':archive.stat().st_size,'sha256':digest(archive),
                                           'matchingHeaders':header_hashes}
        self.retain(self.evidence/'gclient-config.txt',bundle/'gclient-config.txt')
        self.retain(self.evidence/'dependency-revisions.json',bundle/'dependency-revisions.json')
        self.retain(self.evidence/'cipd-installed.json',bundle/'cipd-installed.json')
        self.retain(self.evidence/'args.gn',bundle/'args.gn')
        self.retain(self.evidence/'selected-exports.txt',bundle/'selected-exports.txt')
        for name in ('LICENSE','NOTICE'):
            self.retain(self.ardia/name,bundle/('Ardia-'+name+'.txt'))
        self.retain(self.src/'LICENSE',bundle/'Chromium-LICENSE.txt')
        source_archive = self.root/'derived-ardia-source.tar.gz'
        self.run('archive-derived-ardia-source',(GIT,'archive','--format=tar.gz',
                 '--prefix=derived-ardia-source/','--output='+str(source_archive),'HEAD'),cwd=self.ardia)
        source_files = {
            SOURCE_ARCHIVE: self.root/SOURCE_ARCHIVE,
            'derived-ardia-source.tar.gz': source_archive,
            'source-lock.json': REPOSITORY/'engine/alcove/source-lock.json',
        }
        for name in PATCHES:
            source_files[name] = REPOSITORY/'engine/alcove/patches'/name
        source_destination = bundle/'source'
        source_destination.mkdir()
        published_sources = {}
        for name,path in source_files.items():
            self.retain(path,source_destination/name,MAX_DERIVED_SOURCE_BYTES if path==source_archive else 8*1024*1024)
            published_sources['source/'+name] = {'bytes':path.stat().st_size,'sha256':digest(path)}
        archive.rename(bundle/archive.name)
        finalized = self.record | {'status':'linked-and-packaged','publishedSources':published_sources}
        write_json(bundle/'corresponding-source-receipt.json',finalized)
        bundle.rename(self.evidence.parent/'alcove-engine-source-build-bundle')
        self.record = finalized
        self.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('evidence',type=Path)
    parser.add_argument('--phase',choices=('prepare','full'),default='full')
    args = parser.parse_args()

    # Check the runner environment before creating our build root. Actual OS,
    # image and toolchain checks are part of the recorded preflight.
    require(os.environ.get('GITHUB_ACTIONS')=='true' and os.environ.get('GITHUB_EVENT_NAME')=='workflow_dispatch'
            and os.environ.get('RUNNER_ENVIRONMENT')=='github-hosted','Outside an owned hosted build job')
    temporary = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    evidence = args.evidence.resolve(strict=True)
    require(evidence.parent==temporary and evidence.name=='alcove-engine-source-build-evidence',
            'Evidence must be in its designated runner-owned directory')
    root = temporary/'alcove-engine-source-build-work'
    root.mkdir(mode=0o700)
    os.umask(0o077)

    def interrupted(signum,_frame):
        raise BuildError(f'Owned build stopped by signal {signum}')

    signal.signal(signal.SIGTERM,interrupted)
    signal.signal(signal.SIGINT,interrupted)
    builder = Builder(root,evidence,args.phase)
    try:
        builder.preflight()
        manifest,lock = package_manifest(REPOSITORY)
        builder.acquire(manifest)
        builder.patch(lock)
        builder.bootstrap_depot_python()
        builder.sync()
        builder.record['status'] = '01-probe-depot-gn'
        builder.save()
        builder.record['depotPython']['gnVersion'] = builder.quick(str(builder.depot/'gn'),'--version',cwd=builder.src)
        builder.save()
        builder.generate()
        if args.phase=='full':
            builder.compile_framework()
            builder.archive()
        else:
            builder.record['status'] = 'prepare-only-complete'
            builder.save()
    except (BuildError,OSError,subprocess.SubprocessError,ValueError,KeyError,tarfile.TarError) as error:
        builder.record.update(status='failed',failedDuring=builder.record['status'],failure=str(error))
        builder.save()
        raise SystemExit(str(error)) from error


if __name__ == '__main__':
    main()
