"""Run the local compiler driver against owned small process and file fixtures."""
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import sys
import subprocess
import tarfile
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
DRIVER = ROOT / 'scripts/build-local-derived-engine.py'
SPEC = importlib.util.spec_from_file_location('local_engine_compiler_checks_driver', DRIVER)


class LocalEngineCompilerChecks(unittest.TestCase):
    def setUp(self):
        self.assertTrue(DRIVER.is_file(), 'the persistent compiler driver is unavailable')
        self.driver = importlib.util.module_from_spec(SPEC)
        SPEC.loader.exec_module(self.driver)
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name).resolve() / 'compile'
        self.root.mkdir(mode=0o700)
        self.state = self.root / 'local-compiler.json'
        self.prepare = {'phase': 'prepared', 'inputs': {'source': 'pinned'}, 'preparedReceiptSHA256': 'a' * 64}
        self.proof = {'inputs': {'source': 'pinned'}, 'reusedUnchangedObject': True, 'rebuiltChangedInput': True}

    def test_missing_toolchain_refuses_before_creating_workspace(self):
        absent = self.root / 'untouched'
        with patch.object(self.driver.READINESS, 'inspect', return_value={'reasons': ['Missing full Xcode']}):
            result = self.driver.main(['prepare', '--workspace', str(absent),
                                       '--developer-dir', '/Applications/Unavailable.app/Contents/Developer'])
        self.assertEqual(result, 78)
        self.assertFalse(absent.exists())

    def test_xcode_27_requires_its_actual_sdk_and_exact_build(self):
        readiness = self.driver.READINESS
        developer = self.root / 'Xcode.app/Contents/Developer'
        developer.mkdir(parents=True)
        (developer.parent / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.apple.dt.Xcode'}))
        executable = developer / 'usr/bin/xcodebuild'
        executable.parent.mkdir(parents=True)
        executable.write_bytes(b'unexecuted owned tool fixture')
        executable.chmod(0o700)
        sdk_base = developer / 'Platforms/MacOSX.platform/Developer/SDKs'
        sdk = sdk_base / 'MacOSX27.2.sdk'
        sdk.mkdir(parents=True)
        available_sdk = '27.2'
        selected_path = sdk
        xcode = '27.2'
        build = '27B52'
        os_version = '26.7.1'

        def observe(*argv, developer=None):
            value = {
                '-productVersion': os_version, 'hw.ncpu': '8', 'hw.memsize': str(32 << 30),
                '-p': str(readiness.DEFAULT_DEVELOPER_DIR),
                '-version': f'Xcode {xcode}\nBuild version {build}', '--show-sdk-version': available_sdk,
                '--show-sdk-path': str(selected_path), 'metal': str(executable), 'metallib': str(executable),
            }[argv[-1]]
            return {'exit': 0, 'stdout': value, 'stderr': ''}

        settings = sdk / 'SDKSettings.json'
        with patch.object(readiness, 'observe', side_effect=observe), \
             patch.object(readiness.platform, 'system', return_value='Darwin'), \
             patch.object(readiness.platform, 'machine', return_value='arm64'):
            settings.write_text('{"CanonicalName":"macosx27.2"}')
            report = readiness.inspect(self.root, developer, minimum_free=0)
            self.assertEqual(report['reasons'], [])
            self.assertEqual(report['status'], 'ready-for-owned-metal-compile-and-link')
            self.assertFalse(report['metalCompileVerified'])
            xcode, build = '27.3', '27C47'
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            available_sdk = '27.3'
            selected_path = sdk_base / 'MacOSX27.3.sdk'
            selected_path.mkdir()
            (selected_path / 'SDKSettings.json').write_text('{"CanonicalName":"macosx27.3"}')
            self.assertEqual(readiness.inspect(self.root, developer, minimum_free=0)['reasons'], [])
            xcode, available_sdk, selected_path = '27.2', '27.2', sdk
            build = '27B48'
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            build = '27B52'
            os_version = '26.5.1'
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            os_version = '26.7.1'
            available_sdk = '26.5'
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            available_sdk = '27.2'
            settings.write_text('{"CanonicalName":"macosx26.5"}')
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            foreign = self.root / 'Foreign.sdk'
            sdk.rename(foreign)
            (foreign / 'SDKSettings.json').write_text('{"CanonicalName":"macosx27.2"}')
            sdk.symlink_to(foreign, target_is_directory=True)
            self.assertTrue(readiness.inspect(self.root, developer, minimum_free=0)['reasons'])
            xcode, build, available_sdk = '26.5', '17F42', '26.5'
            selected_path = sdk_base / 'MacOSX26.5.sdk'
            selected_path.mkdir()
            (selected_path / 'SDKSettings.json').write_text('{"CanonicalName":"macosx26.5"}')
            self.assertEqual(readiness.inspect(self.root, developer, minimum_free=0)['reasons'], [])

    def test_fresh_prepare_refuses_existing_work_without_touching_it(self):
        (self.root / 'sentinel').write_bytes(b'keep')
        with self.assertRaises(self.driver.BuildError):
            with self.driver.workspace_lock(self.root, create=True):
                self.fail('prepare entered an existing checkout')
        self.assertEqual((self.root / 'sentinel').read_bytes(), b'keep')

    def test_second_invocation_cannot_take_active_workspace(self):
        with self.driver.workspace_lock(self.root, create=False):
            with self.assertRaises(self.driver.BuildError):
                with self.driver.workspace_lock(self.root, create=False):
                    self.fail('concurrent owner entered the compiler workspace')

    def test_resume_refuses_missing_checkpoint_even_with_probe(self):
        with self.assertRaises(self.driver.BuildError):
            self.driver.permit_phase('resume', self.prepare | {'phase': 'build-interrupted'},
                                     {'source': 'pinned'}, self.proof)

    def test_resume_requires_observed_reuse_and_exact_identity(self):
        state = self.prepare | {'phase': 'build-interrupted', 'checkpoint': {'sha256': 'c' * 64},
                                'ownedCompilerSession': {'quiescent': True}}
        for inputs, proof in [({'source': 'changed'}, self.proof), ({'source': 'pinned'}, None),
                              ({'source': 'pinned'}, self.proof | {'reusedUnchangedObject': False})]:
            with self.subTest(inputs=inputs, proof=proof), self.assertRaises(self.driver.BuildError):
                self.driver.permit_phase('resume', state, inputs, proof)
        self.driver.permit_phase('resume', state, {'source': 'pinned'}, self.proof)
        with self.assertRaises(self.driver.BuildError):
            self.driver.permit_phase('build', state, {'source':'pinned'}, self.proof)

    def test_source_seal_excludes_generated_out_and_checks_stable_input(self):
        tree = self.root / 'src'
        tree.mkdir()
        source = tree / 'input.cc'
        source.write_bytes(b'old')
        output = tree / 'out'
        output.mkdir()
        object_file = output / 'input.o'
        object_file.write_bytes(b'obj1')
        game = tree / 'game.html'
        game.write_bytes(b'fixed bytes')
        initial = self.driver.file_seal(self.root, [tree], [output], [game])
        object_file.write_bytes(b'obj2')
        game.unlink()
        game.write_bytes(b'fixed bytes')
        self.assertEqual(initial, self.driver.file_seal(self.root, [tree], [output], [game]))
        source.write_bytes(b'new')
        self.assertNotEqual(initial, self.driver.file_seal(self.root, [tree], [output], [game]))

    def test_regenerated_chromium_inputs_require_original_bytes_and_modes(self):
        src, ardia = self.root / 'src', self.root / 'ardia'
        target = src / 'chrome/browser/ardia/nested/ac_tab.cc'
        source = ardia / 'engine/chromium/src/chrome/browser/ardia/nested/ac_tab.cc'
        for path in (target, source):
            path.parent.mkdir(parents=True)
            path.write_bytes(b'expected')
        profile = src / 'profile.profdata'
        profile.write_bytes(b'profile')
        def seal():
            paths = self.driver.refreshed_inputs(src, ardia, profile)
            return self.driver.file_seal(self.root, [src], content_only=paths)
        original = seal()
        for path in (profile, target):
            path.unlink()
            path.write_bytes(b'profile' if path == profile else b'expected')
        self.assertEqual(original, seal())
        os.chmod(target, 0o700)
        self.assertNotEqual(original, seal())
        os.chmod(target, source.stat().st_mode & 0o777)
        profile.write_bytes(b'changed')
        self.assertNotEqual(original, seal())
        profile.write_bytes(b'profile')
        target.write_bytes(b'modified')
        with self.assertRaises(self.driver.BuildError):
            seal()
        target.unlink()
        with self.assertRaises(self.driver.BuildError):
            seal()
        target.symlink_to(source)
        with self.assertRaises(self.driver.BuildError):
            seal()
        target.unlink()
        target.write_bytes(source.read_bytes())
        target.with_name('extra.cc').write_bytes(b'extra')
        with self.assertRaises(self.driver.BuildError):
            seal()

    def test_launcher_exit_alone_cannot_authorize_resume(self):
        state = self.prepare | {
            'phase': 'build-interrupted', 'checkpoint': {'sha256': 'c' * 64}, 'launcherGroupFinished': True,
        }
        with self.assertRaises(self.driver.BuildError):
            self.driver.permit_phase('resume', state, {'source': 'pinned'}, self.proof)

    @unittest.skipUnless(os.environ.get('ALCOVE_TEST_OWNED_PROCESS_CENSUS') == '1',
                         'requires permission to census kernel process metadata')
    def test_separate_process_group_is_seen_after_launcher_and_pipe_exit(self):
        for exit_code in (0, 1):
            with self.subTest(exit_code=exit_code):
                paths = self.root / f'attempt-{exit_code}'
                builder = self.driver.LocalBuilder(self.root, paths, 'build',
                                                   Path('/Applications/Test.app/Contents/Developer'), {})
                parent = ('import subprocess, sys; from pathlib import Path; '
                          'p=subprocess.Popen([sys.executable, "-c", "import time; time.sleep(4)"], '
                          'process_group=0, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); '
                          'Path("child.pid").write_text(str(p.pid)); sys.exit(int(sys.argv[1]))')
                with self.assertRaises(self.driver.BuildError):
                    builder.run('05-build-framework', (sys.executable, '-c', parent, str(exit_code)), cwd=paths)
                child = int((paths / 'child.pid').read_text())
                [entry] = json.loads((paths / 'build.json').read_text())['steps']
                self.assertTrue(entry['logDrained'])
                self.assertEqual(entry['exit'], exit_code)
                self.assertEqual(os.getpgid(child), child)
                witness = entry.get('ownedCompilerSession', {})
                self.assertEqual(os.getsid(child), witness.get('sessionID'))
                self.assertIn(child, witness.get('liveMemberPIDs', []))
                self.assertFalse(witness.get('quiescent', True))

    @unittest.skipUnless(os.environ.get('ALCOVE_TEST_OWNED_PROCESS_CENSUS') == '1',
                         'requires permission to census kernel process metadata')
    def test_empty_owned_session_after_launcher_exit_is_proved(self):
        for exit_code in (0, 1):
            with self.subTest(exit_code=exit_code):
                builder = self.driver.LocalBuilder(self.root, self.root / f'attempt-{exit_code}', 'build',
                                                   Path('/Applications/Test.app/Contents/Developer'), {})
                argv = (sys.executable, '-c', f'raise SystemExit({exit_code})')
                if exit_code == 0:
                    builder.run('05-build-framework', argv, cwd=self.root)
                else:
                    with self.assertRaises(self.driver.BuildError):
                        builder.run('05-build-framework', argv, cwd=self.root)
                self.assertTrue(builder.compiler_session['quiescent'])
                self.assertEqual(builder.compiler_session['emptyObservations'], 2)

    def test_process_census_refusal_cannot_prove_quiescence(self):
        with patch.object(self.driver.subprocess, 'run', side_effect=PermissionError('fixture refusal')):
            witness = self.driver.observe_compiler_session(42)
        self.assertFalse(witness['quiescent'])
        self.assertEqual(witness['emptyObservations'], 0)

    @unittest.skipUnless(sys.platform == 'darwin', 'requires macOS bsdtar')
    def test_portable_archive_excludes_appledouble_and_keeps_links(self):
        framework = self.root / 'Chromium Framework.framework'
        framework.mkdir()
        image = framework / 'native'
        image.write_bytes(b'unchanged')
        subprocess.run(['/usr/bin/xattr', '-w', 'com.alcove.fixture', 'owned metadata', image], check=True, timeout=15)
        (framework / 'api').symlink_to(image.name)
        target = self.root / 'test.tar.xz'
        command = self.driver.HOSTED.framework_archive_command(target, self.root, framework.name)
        subprocess.run(command, check=True, timeout=15)
        with tarfile.open(target, 'r:xz') as archive:
            self.assertEqual(set(archive.getnames()), {framework.name, framework.name+'/native', framework.name+'/api'})
            self.assertEqual(archive.getmember(framework.name+'/api').linkname, 'native')
            self.assertEqual(archive.extractfile(framework.name+'/native').read(), b'unchanged')

    def test_archive_retry_checks_receipt_and_compiler_before_reuse(self):
        driver = self.driver
        self.assertGreaterEqual(driver.HOSTED.MAX_DERIVED_SOURCE_BYTES, 151_839_784)
        self.assertLessEqual(driver.HOSTED.MAX_DERIVED_SOURCE_BYTES, 160_000_000)
        current = {name:driver.digest(ROOT / name) for name in driver.PRODUCER_FILES}
        packager = {'filesSHA256':current}
        compiler = {'filesSHA256':current | {
            'scripts/build-hosted-derived-engine.py':'590046414711d3b80462f4d473c5962590aaa45ef2047da56eff985bfba6c694',
            'scripts/build-local-derived-engine.py':'1d20a2461f482628dded74c8ad318a6e9acbe25b186414098393279159cf41a0',
        }}
        attempt = self.root / 'receipts/1-package'
        report = attempt / 'evidence/build.json'
        report.parent.mkdir(parents=True)
        binding = {'preparedReceiptSHA256':'1'*64,'compiledReceiptSHA256':'2'*64,'linkedOutput':{'entries':3}}
        inputs = {'producer':compiler, 'source':{'ardia':{'commit':'4'*40}}}
        state = dict(binding, phase='package-failed',lastAttempt=str(attempt), inputs=inputs)
        report.write_text(json.dumps(dict(status='failed',phase='package',provenance=driver.PROVENANCE,
            failedDuring='archive-derived-ardia-source',workspace=str(self.root),producer=compiler,inputs=inputs,
            failure='Missing or oversized evidence: derived-ardia-source.tar.gz',
            localBuildBinding=dict(binding,ardia=inputs['source']['ardia']))))
        reviewed = driver.digest(report)
        def retry():
            return driver.check_package_retry(self.root,state,reviewed,packager)
        retry()
        with self.assertRaises(driver.BuildError):
            driver.check_package_retry(self.root,state,'0'*64,packager)
        with patch.dict(current,{'engine/alcove/source-lock.json':'0'*64}):
            with self.assertRaises(driver.BuildError):
                retry()
        with patch.dict(state,{'phase':'build-failed'}):
            with self.assertRaises(driver.BuildError):
                retry()
        state.update(phase='linked-and-packaged',bundle=str(attempt / 'alcove-engine-source-build-bundle'))
        completed = Path(state['bundle']) / 'corresponding-source-receipt.json'
        completed.parent.mkdir()
        completed.write_text(json.dumps(dict(json.loads(report.read_bytes()),status='linked-and-packaged')))
        reviewed = driver.digest(completed)
        retry()
        with self.assertRaises(driver.BuildError):
            driver.permit_phase('package',state,inputs,None)
        driver.permit_phase('package',state,inputs,None,reviewed_retry=True)
        state['linkedOutput']['entries'] += 1
        with self.assertRaisesRegex(driver.BuildError, 'does not match'):
            retry()

    def test_atomic_receipt_keeps_latest_complete_phase(self):
        self.driver.write_receipt(self.state, {'phase': 'prepared'})
        self.driver.write_receipt(self.state, {'phase': 'building', 'checkpoint': None})
        self.assertEqual(json.loads(self.state.read_text()), {'phase': 'building', 'checkpoint': None})
        self.assertEqual(list(self.root.glob('*.tmp')), [])

    def test_metal_refusal_retires_no_target_workspace_and_retains_evidence(self):
        target = self.root / 'build-target'

        def broken_metal(builder):
            self.assertFalse(target.exists())
            (builder.evidence / 'failed.metal.log').write_text('missing licensed tool')
            raise self.driver.BuildError('Metal compile failed')

        with patch.object(self.driver.READINESS, 'inspect', return_value={'reasons': []}), \
             patch.object(self.driver.LocalBuilder, 'metal', broken_metal), \
             patch.object(self.driver.LocalBuilder, 'acquire', side_effect=AssertionError('source acquired')):
            result = self.driver.main(['prepare', '--workspace', str(target)])
        self.assertEqual(result, 1)
        self.assertFalse(target.exists())
        [log] = self.root.glob('alcove-local-metal-preflight-*/evidence/failed.metal.log')
        self.assertEqual(log.read_text(), 'missing licensed tool')
        receipt = json.loads(log.with_name('build.json').read_text())
        self.assertEqual(receipt['status'], 'failed')
        self.assertEqual(receipt['failure'], 'Metal compile failed')
        self.assertFalse(receipt['provenance']['hostedProducer'])

    def test_same_tree_head_change_rejects_corresponding_source_before_archive(self):
        builder = self.driver.LocalBuilder(self.root, self.root / 'attempt', 'package',
                                           Path('/Applications/Test.app/Contents/Developer'), {})
        builder.ardia.mkdir()
        builder.env.pop('DEVELOPER_DIR')

        def git(*args):
            command = ('/usr/bin/git', '-c', 'user.name=Owned fixture', '-c', 'user.email=fixture@invalid', *args)
            return subprocess.check_output(command, cwd=builder.ardia, env=builder.env, text=True).strip()

        git('init', '-q')
        (builder.ardia / 'source.cc').write_bytes(b'static owned fixture')
        git('add', 'source.cc')
        git('commit', '-q', '-m', 'Prepared')
        initial = {'commit': git('rev-parse', 'HEAD'), 'tree': git('rev-parse', 'HEAD^{tree}')}
        working_files = self.driver.file_seal(self.root, [builder.ardia])
        git('commit', '--allow-empty', '-q', '-m', 'Same files but different ownership')
        self.assertEqual(working_files, self.driver.file_seal(self.root, [builder.ardia]))
        self.assertNotEqual(git('rev-parse', 'HEAD'), initial['commit'])
        builder.record['inputs'] = {'source': {'ardia': initial}}
        with self.assertRaises(self.driver.BuildError):
            builder.run('archive-derived-ardia-source',
                        ('/usr/bin/git', 'archive', '--format=tar.gz', '--output=' + str(self.root / 'unexpected'), 'HEAD'),
                        cwd=builder.ardia)
        self.assertFalse((self.root / 'unexpected').exists())

    def test_resume_leaves_checkout_and_output_in_original_place(self):
        paths = self.root / 'receipts/earlier-prepare/evidence'
        paths.mkdir(parents=True)
        prepared = paths / 'build.json'
        aria = {'commit': 'a' * 40, 'tree': 'b' * 40}
        prepared.write_text(json.dumps({'status': 'prepared', 'provenance': self.driver.PROVENANCE, 'derivedSource': aria}))
        output = self.root / 'chromium/chromium_git/chromium/src/out/Release_GN_arm64'
        output.mkdir(parents=True)
        original = output / 'owned.o'
        original.write_bytes(b'object')
        checkpoint = self.driver.file_seal(self.root, [output])
        inputs = {'producer': {'commit': 'owned'}, 'toolchain': {'sdk': '26.5'}, 'source': {'seal': 'unchanged', 'ardia': aria}}
        state = self.prepare | {
            'phase': 'build-interrupted', 'provenance': self.driver.PROVENANCE, 'inputs': inputs,
            'preparedReceipt': str(paths), 'preparedReceiptSHA256': self.driver.digest(prepared),
            'checkpoint': checkpoint, 'ownedCompilerSession': {'quiescent': True},
            'reuseProof': self.proof | {'inputs': inputs},
        }
        self.driver.write_receipt(self.state, state)
        initial_inode = original.stat().st_ino

        def compile_fixture(builder):
            self.assertEqual(builder.out, output)
            builder.run('05-build-framework', (sys.executable, '-c',
                         'from pathlib import Path; assert Path("owned.o").read_bytes()==b"object"; '
                         'Path("linked").write_bytes(b"mock link")'), cwd=output)

        with patch.object(self.driver.LocalBuilder, 'producer_identity', return_value=inputs['producer']), \
             patch.object(self.driver.LocalBuilder, 'tool_identity', return_value=inputs['toolchain']), \
             patch.object(self.driver.LocalBuilder, 'input_seal', return_value=inputs['source']), \
             patch.object(self.driver.LocalBuilder, 'sync', side_effect=AssertionError('resync reached')), \
             patch.object(self.driver, 'observe_compiler_session', return_value={'quiescent': True}), \
             patch.object(self.driver.LocalBuilder, 'compile_framework', compile_fixture):
            args = SimpleNamespace(phase='resume', deadline_seconds=None)
            self.driver.run_phase(args, self.root, Path('/Applications/Test.app/Contents/Developer'), {})
        after = json.loads(self.state.read_text())
        self.assertEqual(after['phase'], 'compiled')
        self.assertEqual(original.stat().st_ino, initial_inode)
        self.assertEqual(after['preparedReceiptSHA256'], state['preparedReceiptSHA256'])
        compiled = Path(after['compiledReceipt']) / 'build.json'
        self.assertEqual(self.driver.digest(compiled), after['compiledReceiptSHA256'])
        self.assertFalse(json.loads(compiled.read_text())['provenance']['runtimeQualified'])

    def test_compile_interrupt_retains_outputs_and_bounded_logs(self):
        builder = self.driver.LocalBuilder(self.root, self.root / 'attempt', 'build',
                                           Path('/Applications/Test.app/Contents/Developer'), {})
        code = ('from pathlib import Path; import signal, sys, time; '
                'signal.signal(signal.SIGTERM, lambda *_: sys.exit(0)); '
                'Path("owned.o").write_bytes(b"fixture"); '
                'sys.stdout.buffer.write(b"p" * 800000); sys.stdout.flush(); time.sleep(60)')
        with self.assertRaises(self.driver.StageInterrupted):
            builder.run('05-build-framework', (sys.executable, '-c', code), cwd=self.root, timeout=1)
        info = json.loads((self.root / 'attempt/build.json').read_text())
        step = info['steps'][0]
        self.assertTrue(step['interrupted'])
        self.assertTrue(step['logDrained'])
        self.assertEqual(step['logBytesSeen'], 800000)
        self.assertEqual((self.root / 'owned.o').read_bytes(), b'fixture')
        self.assertLess((self.root / 'attempt/05-build-framework.log').stat().st_size, 800000)
        self.assertEqual(info['provenance']['kind'], 'local-compiler')

    def test_compile_reaps_parent_after_descendant_graceful_log(self):
        builder = self.driver.LocalBuilder(self.root, self.root / 'attempt', 'build',
                                           Path('/Applications/Test.app/Contents/Developer'), {})
        child = ('import signal, time, sys; '
                 'signal.signal(signal.SIGTERM, lambda *_: (time.sleep(.15), print("grace", flush=True), sys.exit(0))); '
                 'print("ready", flush=True); time.sleep(60)')
        parent = f'import subprocess, sys; subprocess.Popen([sys.executable, "-c", {child!r}])'
        with self.assertRaises(self.driver.StageInterrupted):
            builder.run('05-build-framework', (sys.executable, '-c', parent), cwd=self.root, timeout=1)
        self.assertEqual((self.root / 'attempt/05-build-framework.log').read_bytes(), b'ready\ngrace\n')


if __name__ == '__main__':
    unittest.main()
