"""Offline artifact intake tests with owned tar files and a temporary Git producer."""
from copy import deepcopy
from importlib.util import module_from_spec, spec_from_file_location
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import derived_engine_input_checks as fixture
from derived_app_packaging_checks import PACKAGER

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / 'scripts/verify-local-derived-chromium-inputs.py'
SPEC = spec_from_file_location('local_derived_input_checks_verifier', SCRIPT)
AR = {'commit': '2' * 40, 'tree': '5' * 40}
SDK = '/Applications/Xcode_26.5.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk'
DEV = '/Applications/Xcode_26.5.app/Contents/Developer'
RELEASE_FLAGS = {'is_official_build':'true', 'chrome_pgo_phase':'2', 'target_cpu':'"arm64"', 'target_os':'"mac"',
                 'is_chrome_branded':'false', 'use_thin_lto':'true', 'use_siso':'true', 'use_remoteexec':'false'}
pin = fixture.pin


class LocalDerivedInputChecks(unittest.TestCase):
    def setUp(self):
        self.assertTrue(SCRIPT.is_file(), 'local producer intake is missing')
        self.local = module_from_spec(SPEC)
        SPEC.loader.exec_module(self.local)
        self.shared = self.local.VERIFIER
        self.hosted = self.shared.HOSTED
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.bundle = self.root / 'input'
        self.bundle.mkdir()
        self.producer_repo = self.root / 'producer'
        self.producer_repo.mkdir()
        self.manifest_path = self.root / 'approved-local.json'

        framework, _, image = fixture.DerivedInputChecks.framework(self)
        with tarfile.open(self.bundle / self.shared.FRAMEWORK_ARCHIVE, 'w:xz', dereference=False) as archive:
            archive.add(framework, arcname=framework.name)
        self.image = pin(image.read_bytes())
        data = {name:b'owned fixture' for name in self.shared.FILE_LIMITS
                if name not in (self.shared.FRAMEWORK_ARCHIVE, self.shared.PUBLISHER_RECEIPT,
                                'source/derived-ardia-source.tar.gz')}
        data[self.shared.OBJC_HEADER] = b'owned Objective-C header'
        data[self.shared.C_HEADER] = b'owned C ABI header'
        data[self.shared.FRAMEWORK_INVENTORY] = json.dumps(
            self.shared.published_inventory(self.shared.PREVIEW.inventory(framework))).encode()
        data['dependency-revisions.json'] = json.dumps({'src': {'url': self.hosted.CHROMIUM_URL,
                                                                'rev': self.hosted.CHROMIUM_COMMIT}}).encode()
        siso = {'package': 'build/siso/mac-arm64',
                'pin': {'package': 'build/siso/mac-arm64', 'instance_id': self.hosted.SISO_INSTANCE}}
        data['cipd-installed.json'] = json.dumps({'result': {'src/third_party/siso/cipd': [siso]}}).encode()
        source_package = REPO / 'engine/alcove'
        lock = json.loads((source_package / 'source-lock.json').read_bytes())
        for name in lock['patches']:
            data['source/' + name] = (source_package / 'patches' / name).read_bytes()
        lock['patches'][self.shared.SOURCE.IDENTITY_PATCH]['postimages'][self.shared.SOURCE.PUBLIC_HEADER] = pin(data[self.shared.C_HEADER])['sha256']
        data[self.shared.SOURCE_LOCK] = json.dumps(lock).encode()
        for name, content in data.items():
            self.write(self.bundle / name, content)

        producer_hashes = {}
        for name in self.local.DRIVER.PRODUCER_FILES:
            if name.startswith('engine/alcove/'):
                content = data[name.replace('engine/alcove/patches/', 'source/').replace('engine/alcove/source-lock.json', self.shared.SOURCE_LOCK)]
            else:
                content = f'owned producer fixture {name}'.encode()
            self.write(self.producer_repo / name, content)
            producer_hashes[name] = pin(content)['sha256']

        def git(*args):
            return subprocess.check_output(('/usr/bin/git', '-c', 'user.name=Owned fixture', '-c',
                                            'user.email=fixture@invalid', *args),
                                           cwd=self.producer_repo, text=True, timeout=15).strip()
        git('init','-q')
        git('add','.')
        git('commit','--no-gpg-sign','-qm','Exact owned producer')
        self.producer = {'commit': git('rev-parse','HEAD'), 'filesSHA256': producer_hashes}

        stock = 'source/' + self.hosted.SOURCE_ARCHIVE
        source_members = {
            'engine/ardiacore/src/ardia/core/public/ArdiaCore.h': data[self.shared.OBJC_HEADER],
            self.shared.SOURCE.PUBLIC_HEADER: data[self.shared.C_HEADER],
            'LICENSE': data['Ardia-LICENSE.txt'], 'NOTICE': data['Ardia-NOTICE.txt'],
        }
        preview = self.shared.PREVIEW
        pins = {name:(len(blob), pin(blob)['sha256']) for name,blob in (
            (preview.HEADER_INPUT, data[self.shared.OBJC_HEADER]), (self.hosted.SOURCE_ARCHIVE, data[stock]))}
        for name in preview.POLICY_INPUTS:
            blob = ('owned policy '+name).encode()
            source_members['packages/ardiacore/scripts/signing/' + name] = blob
            pins['references/launch-policy/' + name] = (len(blob), pin(blob)['sha256'])
        self.write_source(AR['commit'], source_members)
        for patcher in (patch.object(self.shared, 'REPO', self.producer_repo), patch.dict(preview.INPUTS, pins)):
            patcher.start()
            self.addCleanup(patcher.stop)

        base = self.local.DRIVER.PROVENANCE
        def observed(value):
            return {'exit':0, 'stdout':value, 'stderr':''}
        self.runtime = {'system':'Darwin','architecture':'arm64','fullXcodeBundlePresent':True,
                        'status':'ready-for-owned-metal-compile-and-link','reasons':[],
                        'selectedXcode':observed('Xcode 26.5\nBuild version 17F42'),'selectedSDK':observed('26.5'),
                        'selectedSDKPath':observed(SDK),'requestedDeveloperDirectory':DEV,'macOS':observed('26.7.2'),
                        'engineSourceBuildStarted':False,'nativeExecution':False}
        self.toolchain = {'device': 9,'developer':DEV,'xcode':'Xcode 26.5\nBuild version 17F42', 'sdkPath':SDK,
                          'macOS':'26.7.2','mount':'/','workspace':'/owned/workspace','tools':{}}
        tools = self.toolchain['tools']
        for tool,path in {'xcodebuild':DEV+'/usr/bin/xcodebuild','sdkSettings':SDK+'/SDKSettings.json',
                          'clang':DEV+'/clang','ld':DEV+'/ld','python':'/usr/bin/python3',
                          'metal':'/owned/metal','metallib':'/owned/metallib'}.items():
            tools[tool] = {'path':path,'sha256':pin(tool.encode())['sha256']}
            if tool in ('metal','metallib'):
                self.runtime[tool] = observed(path)
        self.source = {
            'ardia':AR.copy(), 'files':{'sha256':'7'*64,'entries':41},
            'dependencyRevisionsSHA256':pin(data['dependency-revisions.json'])['sha256'],
            'cipdInventorySHA256':pin(data['cipd-installed.json'])['sha256'],
            'outArgsSHA256':pin(data['args.gn'])['sha256'],
            'installedToolSHA256': {self.local.DRIVER.SISO:'8'*64,
                                     'third_party/llvm-build/Release+Asserts/bin/clang':'9'*64},
            'otherPinnedInputsSHA256':{self.hosted.SOURCE_ARCHIVE:pin(data[stock])['sha256'],
                                       **{value[4]:value[5] for value in self.hosted.HELIUM}},
        }
        self.derived = AR | {'engineKey':'3'*40,'baseEngineKey':'0'*40,
                             'patchPostimages':{k:v for p in lock['patches'].values() for k,v in p['postimages'].items()},
                             'sourceLockSHA256':pin(data[self.shared.SOURCE_LOCK])['sha256']}
        checkout_heads = {'ardia':{'commit':self.hosted.ARDIA_COMMIT}, 'chromium':{'commit':self.hosted.CHROMIUM_COMMIT},
                          'depot-tools':{'commit':self.hosted.DEPOT_COMMIT,'tree':self.hosted.DEPOT_TREE},
                          **{row[0]:{'commit':row[3]} for row in self.hosted.HELIUM}}
        pgo = {'bytes':self.hosted.PGO_DECODED_BYTES,'sha256':self.hosted.PGO_DECODED_SHA256}
        self.common = {'schema':1,'provenance':base,'runtime':self.runtime,'workspace':'/owned/workspace',
                       'producer':self.producer,'toolchain':self.toolchain,'derivedSource':self.derived}
        self.prepared = {'phase':'prepare','status':'prepared','checkouts':checkout_heads,
                         'metalPreflight':{'evidence':'/owned/metal-preflight/evidence','receiptSHA256':'4'*64,
                                           'probe':pin(b'MTLBfixture')},
                         'armPGO':{'filename':self.hosted.PGO,'marker':{'expected':self.hosted.PGO,'observed':self.hosted.PGO},
                                   'decodedCompilerInput':{'expected':pgo,'observed':pgo}},
                         'installedBuildTools':{'siso':siso,'clangSHA256':'9'*64},
                         'effectiveGNArguments':{key:f'{key} = {value}' for key,value in RELEASE_FLAGS.items()},
                         'xcodeSelection':{'hermeticToolchainSelector':'0','systemDeveloperDirectory':DEV},
                         'sisoEnvironmentSHA256':'3'*64, 'sync':{'chromiumDEPS':self.hosted.DEPS_SHA,
                                                                 'selectedArdiaSiso':self.hosted.SISO_INSTANCE}}
        self.compiled = {'phase':'build','status':'compiled',
                         'buildWorkerPolicy':{'sisoDependenciesPresent':True},
                         'steps':[{'stage':'05-build-framework','exit':0,'logDrained':True,
                                   'command':['/owned/workspace/ardia/scripts/agent/engine-build','--wait','10','chrome_framework'],
                                   'ownedCompilerSession':{'sessionID':42,'quiescent':True,'emptyObservations':2}}]}
        self.published = {'phase':'package','status':'linked-and-packaged','image':{'architecture':'arm64',**self.image},
                          'steps':[{'stage':'package-derived-framework','exit':0},
                                   {'stage':'archive-derived-ardia-source','exit':0,'command':['git','archive',AR['commit']]}]}
        self.bind = {'linkedOutput':{'sha256':'8'*64,'entries':11}, 'ardia':AR.copy()}

    def write(self, path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)

    def write_source(self, commit, members):
        with tarfile.open(self.bundle / 'source/derived-ardia-source.tar.gz', 'w:gz', format=tarfile.PAX_FORMAT,
                          pax_headers={'comment':commit}) as archive:
            for name, contents in members.items():
                member = tarfile.TarInfo('derived-ardia-source/' + name)
                member.size = len(contents)
                archive.addfile(member, io.BytesIO(contents))

    def write_receipts(self, edit=None):
        payloads = {name:deepcopy(self.common | specific)
                    for name,specific in (('prepared',self.prepared), ('compiled',self.compiled), ('published',self.published))}
        files = {name:pin((self.bundle/name).read_bytes()) for name in self.shared.FILE_LIMITS
                 if name != self.shared.PUBLISHER_RECEIPT}
        binding = deepcopy(self.bind)
        inputs = {'source':self.source,'toolchain':self.toolchain,'producer':self.producer}
        payloads['compiled']['inputs'] = deepcopy(inputs)
        payloads['published']['inputs'] = deepcopy(inputs)
        if edit:
            edit(payloads, binding)
        receipt = payloads['published']
        for name in ('prepared','compiled'):
            if name == 'compiled':
                payloads[name]['preparedReceiptSHA256'] = binding['preparedReceiptSHA256']
            raw = json.dumps(payloads[name]).encode()
            binding[name+'ReceiptSHA256'] = pin(raw)['sha256']
            self.write(self.bundle / ('local-provenance/'+name+'.json'),raw)
        receipt.update(preparedReceiptSHA256=binding['preparedReceiptSHA256'], localBuildBinding=binding.copy(),
                       publishedSources={name:value for name,value in files.items() if name.startswith('source/')},
                       publishedArchive={'file':self.shared.FRAMEWORK_ARCHIVE, **files[self.shared.FRAMEWORK_ARCHIVE],
                                         'matchingHeaders':{header:files[header]['sha256']
                                                            for header in (self.shared.OBJC_HEADER,self.shared.C_HEADER)}})
        self.write(self.bundle/self.shared.PUBLISHER_RECEIPT,json.dumps(receipt).encode())
        self.write(self.bundle/'local-provenance/binding.json',json.dumps(
            binding | {'provenance':self.common['provenance'],
                       'sourceArchiveSHA256':files['source/derived-ardia-source.tar.gz']['sha256']}).encode())

    def proposed(self):
        return self.local.propose_approval(self.bundle)

    def consume(self, approval):
        with self.local.verified_inputs(self.bundle, approval, inspect_macho=False) as result:
            return result.report

    def use_xcode_27(self, version='27.2', build='27B52'):
        xcode = f'Xcode {version}\nBuild version {build}'
        developer = '/Applications/Xcode.app/Contents/Developer'
        sdk = developer + f'/Platforms/MacOSX.platform/Developer/SDKs/MacOSX{version}.sdk'
        self.toolchain.update(xcode=xcode, developer=developer, sdkPath=sdk)
        for name, tool in self.toolchain['tools'].items():
            tool['path'] = tool['path'].replace(SDK, sdk).replace(DEV, developer)
        self.runtime['selectedXcode']['stdout'] = xcode
        self.runtime['selectedSDK']['stdout'] = version
        self.runtime['selectedSDKPath']['stdout'] = sdk
        self.runtime['selectedSDKCanonicalName'] = 'macosx' + version
        self.runtime['requestedDeveloperDirectory'] = developer
        self.prepared['xcodeSelection']['systemDeveloperDirectory'] = developer
        return xcode

    def test_local_approval_consumes_real_owned_archives_and_refuses_hosted_route(self):
        self.write_receipts()
        approval=self.proposed()
        raw=json.dumps(approval).encode()
        self.manifest_path.write_bytes(raw)
        report=self.consume(self.local.read_approval(self.manifest_path,pin(raw)['sha256']))
        self.assertEqual(report['approvedArtifact']['kind'],'local-compiler')
        self.assertEqual(report['approvedArtifact']['sourceCommit'],self.producer['commit'])
        self.assertFalse(report['runtimeQualified'])
        self.assertEqual(report['localCompiler']['sdkVersion'], '26.5')
        self.assertEqual(report['frameworkImage'],self.image)
        self.assertGreater(report['typedFrameworkMembers'],10)
        with self.assertRaises(ValueError):
            self.shared.read_approval(self.manifest_path,pin(raw)['sha256'])
        with self.assertRaises(ValueError):
            self.local.read_approval(self.manifest_path,'0'*64)

    def test_approved_file_replacement_is_detected_before_validation(self):
        self.write_receipts()
        approval=self.proposed()
        header=self.bundle/self.shared.C_HEADER
        header.write_bytes(b'x'*header.stat().st_size)
        with self.assertRaisesRegex(ValueError,'approved pin'):
            self.consume(approval)

    def test_local_packager_routes_only_explicit_local_approval_and_checks_sdk(self):
        self.write_receipts()
        raw = json.dumps(self.proposed()).encode()
        self.manifest_path.write_bytes(raw)
        sdk = self.root / 'sdk'
        self.write(sdk / 'SDKSettings.json', b'{"CanonicalName":"macosx26.5"}')
        output = self.root / 'package'
        arguments = (self.bundle, self.manifest_path, pin(raw)['sha256'], output, sdk, self.producer['commit'])
        with self.assertRaisesRegex(ValueError, 'approved artifact provenance'):
            PACKAGER.package(*arguments)
        with patch.object(PACKAGER.VERIFIER, 'load_repo_script', return_value=self.local), \
             patch.object(PACKAGER.platform, 'system', return_value='Darwin'), \
             patch.object(PACKAGER.platform, 'machine', return_value='arm64'), \
             patch.object(self.shared, 'inspect_framework', return_value=set()), \
             patch.object(PACKAGER, 'swift_commands', side_effect=AssertionError('compiler reached')):
            with self.assertRaisesRegex(ValueError, 'App SDK settings differ'):
                PACKAGER.package(*arguments, local_producer=True)
        self.assertFalse(output.exists())

        # Once the app SDK bytes match, the effective Xcode selection must also match.
        self.toolchain['tools']['sdkSettings']['sha256'] = pin((sdk/'SDKSettings.json').read_bytes())['sha256']
        self.write_receipts()
        raw = json.dumps(self.proposed()).encode()
        self.manifest_path.write_bytes(raw)
        arguments = (self.bundle, self.manifest_path, pin(raw)['sha256'], output, sdk, self.producer['commit'])
        with patch.object(PACKAGER.VERIFIER, 'load_repo_script', return_value=self.local), \
             patch.object(PACKAGER.platform, 'system', return_value='Darwin'), \
             patch.object(PACKAGER.platform, 'machine', return_value='arm64'), \
             patch.object(self.shared, 'inspect_framework', return_value=set()), \
             patch.object(PACKAGER.PREVIEW, 'inspect', side_effect=[
                 {'exit':0,'output':'Xcode 27'}, {'exit':0,'output':str(sdk)}, {'exit':0,'output':'26.5'}]), \
             patch.object(PACKAGER, 'swift_commands', side_effect=AssertionError('compiler reached')):
            with self.assertRaisesRegex(ValueError, 'matching full Xcode'):
                PACKAGER.package(*arguments, local_producer=True)
        self.assertFalse(output.exists())

    def test_local_receipt_cannot_supply_hosted_provenance(self):
        self.write_receipts()
        approval=self.proposed()
        approval['provenance']['runID']=42
        raw=json.dumps(approval).encode()
        self.manifest_path.write_bytes(raw)
        with self.assertRaises(ValueError):
            self.local.read_approval(self.manifest_path,pin(raw)['sha256'])

    def test_xcode_27_3_receipt_rejects_mixed_point_releases(self):
        self.use_xcode_27('27.3', '27C47')
        self.write_receipts()
        self.assertEqual(self.consume(self.proposed())['localCompiler']['sdkVersion'], '27.3')
        self.write_receipts(lambda rows,_: rows['compiled']['runtime']['selectedSDK'].update(stdout='27.2'))
        with self.assertRaisesRegex(ValueError, 'toolchain'):
            self.consume(self.proposed())

    def test_xcode_27_2_local_receipt_requires_same_sdk_in_all_phases(self):
        self.use_xcode_27()
        self.write_receipts()
        report = self.consume(self.proposed())
        self.assertEqual(report['localCompiler']['sdkVersion'], '27.2')
        self.assertFalse(report['runtimeQualified'])
        for field, value in (('selectedSDK', {'exit':0,'stdout':'26.5'}),
                             ('selectedSDKCanonicalName', 'macosx26.5'), ('selectedSDKCanonicalName', None)):
            with self.subTest(field=field, value=value):
                self.write_receipts(lambda rows,_: rows['compiled']['runtime'].__setitem__(field,value))
                with self.assertRaisesRegex(ValueError, 'toolchain'):
                    self.consume(self.proposed())
        self.toolchain['sdkPath'] = '/Library/Developer/CommandLineTools/SDKs/MacOSX27.2.sdk'
        self.runtime['selectedSDKPath']['stdout'] = self.toolchain['sdkPath']
        self.write_receipts()
        with self.assertRaisesRegex(ValueError, 'outside the selected Xcode'):
            self.consume(self.proposed())

    def test_xcode_27_2_local_packaging_requires_exact_sdk_and_effective_compiler(self):
        xcode = self.use_xcode_27()
        sdk = self.root / 'sdk'
        exact = b'{"CanonicalName":"macosx27.2"}'
        self.write(sdk / 'SDKSettings.json', exact)
        self.toolchain['tools']['sdkSettings']['sha256'] = pin(exact)['sha256']
        self.write_receipts()
        raw = json.dumps(self.proposed()).encode()
        self.manifest_path.write_bytes(raw)
        output = self.root / 'package'
        arguments = (self.bundle, self.manifest_path, pin(raw)['sha256'], output, sdk, self.producer['commit'])
        with patch.object(PACKAGER.VERIFIER, 'load_repo_script', return_value=self.local), \
             patch.object(PACKAGER.platform, 'system', return_value='Darwin'), \
             patch.object(PACKAGER.platform, 'machine', return_value='arm64'), \
             patch.object(self.shared, 'inspect_framework', return_value=set()), \
             patch.object(PACKAGER, 'freeze_app_source', side_effect=RuntimeError('exact compiler boundary')):
            for data, message in ((b'{"CanonicalName":"macosx26.5"}', 'Require the macOS 27.2 SDK'),
                                  (b'{ "CanonicalName":"macosx27.2" }', 'App SDK settings differ')):
                with self.subTest(data=data):
                    (sdk/'SDKSettings.json').write_bytes(data)
                    with patch.object(PACKAGER.PREVIEW, 'inspect', side_effect=AssertionError('tool probe reached')):
                        with self.assertRaisesRegex(ValueError, message):
                            PACKAGER.package(*arguments, local_producer=True)
                    self.assertFalse(output.exists())
            (sdk/'SDKSettings.json').write_bytes(exact)
            for expected_value, selected_sdk in ((xcode, '26.5'), ('Xcode 27.2\nBuild version 27B48','27.2')):
                with patch.object(PACKAGER.PREVIEW, 'inspect', side_effect=[
                    {'exit':0,'output':expected_value}, {'exit':0,'output':str(sdk)}, {'exit':0,'output':selected_sdk}
                ]):
                    with self.assertRaisesRegex(ValueError, 'matching full Xcode'):
                        PACKAGER.package(*arguments, local_producer=True)
                self.assertFalse(output.exists())
            with patch.object(PACKAGER.PREVIEW, 'inspect', side_effect=[
                {'exit':0,'output':xcode}, {'exit':0,'output':str(sdk)}, {'exit':0,'output':'27.2'}
            ]):
                with self.assertRaisesRegex(RuntimeError, 'exact compiler boundary'):
                    PACKAGER.package(*arguments, local_producer=True)

    def test_rehashed_receipts_still_refuse_wrong_compiler_or_unsettled_session(self):
        changes = (
            ('compiler',lambda rows,_:rows['compiled']['runtime']['selectedXcode'].update(stdout='Xcode 27'), 'toolchain'),
            ('session',lambda rows,_:rows['compiled']['steps'][0]['ownedCompilerSession'].update(quiescent=False), 'session'),
            ('replay',lambda rows,_:rows['published']['steps'][1]['command'].__setitem__(-1,'HEAD'), 'archive'),
            ('pgo',lambda rows,_:rows['prepared']['armPGO']['decodedCompilerInput']['observed'].update(bytes=1), 'PGO'),
        )
        for case,edit,message in changes:
            with self.subTest(case=case):
                self.write_receipts(edit)
                with self.assertRaisesRegex(ValueError,message):
                    self.consume(self.proposed())

    def test_approved_receipts_cannot_change_actual_producer_git_blob(self):
        alter='scripts/build-local-derived-engine.py'
        self.producer['filesSHA256'][alter]='1'*64
        self.write_receipts()
        with self.assertRaisesRegex(ValueError,'producer Git'):
            self.consume(self.proposed())

    def test_reused_framework_requires_both_producer_identities(self):
        self.published['steps'][0]['command'] = ['/usr/bin/tar','--no-mac-metadata']
        self.published['previousPackageReceiptSHA256'] = 'a'*64
        self.write_receipts()
        with self.assertRaisesRegex(ValueError,'retry evidence'):
            self.consume(self.proposed())
        self.published.update(previousPackageReceiptSHA256='a'*64,packageProducer=deepcopy(self.producer))
        self.write_receipts()
        with self.assertRaisesRegex(ValueError,'retry changed'):
            self.consume(self.proposed())
        self.published['packageProducer']['filesSHA256']['scripts/build-local-derived-engine.py'] = 'b'*64
        self.write_receipts()
        with self.assertRaisesRegex(ValueError,'producer Git'):
            self.consume(self.proposed())


if __name__ == '__main__':
    unittest.main(verbosity=2)
