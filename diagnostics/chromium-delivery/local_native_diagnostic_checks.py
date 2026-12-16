"""Exercise the local-to-native handoff using owned archives and Git objects, without native execution."""
from contextlib import redirect_stdout
from importlib.util import module_from_spec, spec_from_file_location
import io
import json
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import local_derived_input_checks as inputs


ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location('local_diagnostic', ROOT / 'diagnostics/original-ublock-native/run-ublock-fixture.py')
RUNNER = module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)
BUILDER = RUNNER.RECIPE
APP = RUNNER.PACKAGER


class LocalNativeDiagnosticChecks(unittest.TestCase):
    def setUp(self):
        fixture = self.fixture = inputs.LocalDerivedInputChecks()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        self.xcode = fixture.use_xcode_27('27.3', '27C47')
        sdk = fixture.root / 'sdk'
        settings = b'{"CanonicalName":"macosx27.3"}'
        fixture.write(sdk / 'SDKSettings.json', settings)
        fixture.toolchain['tools']['sdkSettings']['sha256'] = RUNNER.SOURCE.digest(settings)
        fixture.write_receipts()
        raw = json.dumps(fixture.proposed()).encode()
        fixture.manifest_path.write_bytes(raw)

        # A separate app commit owns the diagnostic entry, adapters and app build scripts.
        checkout = fixture.producer_repo
        names = [*APP.BUILD_SCRIPTS, *APP.LOCAL_BUILD_SCRIPTS, BUILDER.PREPARER, 'scripts/Info.plist',
                 'scripts/Entitlements.plist', 'LICENSE', 'vendor/ardia-engine-services/ac_engine.h',
                 *('vendor/ardia-engine-services/' + name for name in APP.SERVICES)]
        for recipe in (BUILDER.LOCAL_UBLOCK_RECIPE, BUILDER.SMOKE_RECIPE, BUILDER.MOTION_RECIPE,
                       BUILDER.DISPOSABLE_UBLOCK_RECIPE, BUILDER.DISPOSABLE_SMOKE_RECIPE):
            names.extend((*recipe.swift, *recipe.support))
        for name in set(names):
            fixture.write(checkout / name, (ROOT / name).read_bytes())
        for name in ('Sources/BrowserCore/Core.swift', 'Sources/Browser/Page.swift', 'Sources/ChromiumPreview/main.swift',
                     'Sources/Browser/ReaderAssets/asset', 'Resources/WebsiteProtection/asset'):
            fixture.write(checkout / name, b'owned offline input')
        git = ['/usr/bin/git', '-C', str(checkout), '-c', 'user.name=Fixture', '-c', 'user.email=fixture@invalid']
        subprocess.run([*git, 'add', '.'], check=True)
        subprocess.run([*git, 'commit', '--no-gpg-sign', '-qm', 'Offline diagnostic'], check=True)
        commit = subprocess.check_output([*git, 'rev-parse', 'HEAD'], text=True).strip()
        self.options = SimpleNamespace(derived_inputs=fixture.bundle, sdk=sdk, approval_manifest=fixture.manifest_path,
                                       approval_sha256=RUNNER.SOURCE.digest(raw), app_source_commit=commit,
                                       local_producer=True, core_smoke=False, sidebar_motion=False, output=fixture.root / 'out')
        self.local = RUNNER.LocalApproval(commit, self.options.approval_sha256)
        for patcher in (patch.object(BUILDER, 'REPO', checkout), patch.object(APP, 'REPO', checkout),
                        patch.object(BUILDER, 'load_packager', return_value=APP),
                        patch.object(APP.VERIFIER, 'load_repo_script', return_value=fixture.local)):
            patcher.start()
            self.addCleanup(patcher.stop)

    def package(self):
        # Stub just the platform-specific compiler and native image checks.
        real_run = subprocess.run

        def compile_or_git(command, *args, **kwargs):
            if command[:2] != ['/usr/bin/xcrun', 'swiftc']:
                return real_run(command, *args, **kwargs)
            owner = Path(command[command.index('-o') + 1])
            owner.write_bytes(b'owned inert image')
            owner.chmod(0o755)
            return subprocess.CompletedProcess(command, 0)

        def inventory(app, policies):
            framework = app / 'Contents/Frameworks' / RUNNER.PREVIEW.FRAMEWORK
            paths = RUNNER.VERIFIER.framework_roles(framework) | set((app / 'Contents/MacOS').iterdir())
            return [], sorted(p.relative_to(app).as_posix() for p in paths)

        with patch.object(APP.platform, 'system', return_value='Darwin'), patch.object(APP.platform, 'machine', return_value='arm64'), \
             patch.object(self.fixture.shared, 'inspect_framework', return_value=set()), \
             patch.object(APP.PREVIEW, 'inspect', side_effect=[
                 {'exit': 0, 'output': self.xcode}, {'exit': 0, 'output': str(self.options.sdk)},
                 {'exit': 0, 'output': '27.3'}, {'exit': 1, 'output': 'unsealed'}]), \
             patch.object(APP, 'macos_linkage', return_value={'minimumMacOS': '14.0'}), \
             patch.object(APP, 'inspect_owner', return_value={}), patch.object(APP.PREVIEW, 'signing_inventory', inventory), \
             patch.object(subprocess, 'run', compile_or_git):
            return BUILDER.package(self.options)

    def test_local_27_3_prebuilt_verifies_without_ever_launching_an_owner(self):
        for flag, path in (('', 'original-ublock-native/loopback_ublock.py'),
                           ('--core-smoke', 'chromium-actual-native/core-smoke/loopback_core_smoke.py'),
                           ('--sidebar-motion', 'chromium-actual-native/sidebar-motion/loopback_sidebar_motion.py')):
            with self.subTest(flag=flag):
                self.options.core_smoke = flag == '--core-smoke'
                self.options.sidebar_motion = flag == '--sidebar-motion'
                self.options.output = self.fixture.root / ('output' + flag)
                receipt = self.package()
                argv = ['verify', '--local-producer', '--verify-only', '--receipt', str(receipt),
                        '--receipt-sha256', RUNNER.PREVIEW.digest(receipt), '--approval-sha256', self.local.approval_sha256,
                        '--app-source-commit', self.local.app_source_commit, '--loopback-sha256',
                        RUNNER.PREVIEW.digest(ROOT / 'diagnostics' / path)]
                if flag:
                    argv.append(flag)
                output = io.StringIO()
                with patch.object(sys, 'argv', argv), redirect_stdout(output), \
                     patch.object(RUNNER, 'runner_tools', side_effect=AssertionError('runtime requested')), \
                     patch.object(RUNNER, 'OwnedProcess', side_effect=AssertionError('process started')), \
                     patch.object(RUNNER.signal, 'signal'):
                    self.assertEqual(RUNNER.main(), 0)
                result = json.loads(output.getvalue())
                self.assertEqual(result['producer']['kind'], 'local-compiler')
                self.assertFalse(result['engineExecuted'])
                self.assertFalse(result['productQualified'])

    def test_disposable_recipes_require_local_provenance_and_reject_cross_mode_receipts(self):
        self.options.disposable_mac = True
        self.options.local_producer = False
        with self.assertRaisesRegex(ValueError, 'requires --local-producer'):
            BUILDER.select_recipe(self.options)
        self.options.local_producer = self.options.sidebar_motion = True
        with self.assertRaisesRegex(ValueError, 'only uBlock'):
            BUILDER.select_recipe(self.options)
        self.options.sidebar_motion = False
        guard = BUILDER.DIAGNOSTIC + 'DisposableMacRuntime.swift'
        for smoke, hosted, guest in ((False, BUILDER.LOCAL_UBLOCK_RECIPE, BUILDER.DISPOSABLE_UBLOCK_RECIPE),
                                     (True, BUILDER.SMOKE_RECIPE, BUILDER.DISPOSABLE_SMOKE_RECIPE)):
            self.options.core_smoke = smoke
            for disposable, selected, wrong in ((True, guest, hosted), (False, hosted, guest)):
                with self.subTest(smoke=smoke, disposable=disposable):
                    self.options.disposable_mac = disposable
                    self.options.output = self.fixture.root / selected.executable
                    self.assertIs(BUILDER.select_recipe(self.options), selected)
                    receipt = self.package()
                    sha = RUNNER.PREVIEW.digest(receipt)
                    executable, build = RUNNER.checked_bundle(receipt, sha, selected, local=self.local)
                    self.assertEqual(executable.name, selected.executable)
                    self.assertNotEqual(selected.bundle_id, wrong.bundle_id)
                    self.assertEqual(guard in build['fixtureSHA256'], disposable)
                    self.assertEqual('diagnostics/sidebar-display-clock/CaptureRuntime.swift' in build['fixtureSHA256'],
                                     not disposable)
                    self.assertEqual('ALCOVE_DISPOSABLE_MAC' in build['commands'][1], disposable)
                    with self.assertRaisesRegex(ValueError, 'disposable Mac'):
                        RUNNER.checked_bundle(receipt, sha, wrong, local=self.local)
                    if disposable:
                        self.assertIs(build['productQualified'], False)
                        self.assertEqual(build['executionTarget'], 'disposable-mac')
                        with self.assertRaisesRegex(ValueError, 'local disposable Mac'):
                            RUNNER.checked_bundle(receipt, sha, selected)
                        build['fixtureSHA256'][guard] = '0' * 64
                        receipt.write_text(json.dumps(build))
                        with self.assertRaisesRegex(ValueError, 'fixture sources'):
                            RUNNER.checked_bundle(receipt, RUNNER.PREVIEW.digest(receipt), selected, local=self.local)

    def test_disposable_supervisor_isolates_guest_and_keeps_failed_launch_evidence(self):
        self.options.disposable_mac = True
        self.options.receipt = self.package()
        self.options.receipt_sha256 = RUNNER.PREVIEW.digest(self.options.receipt)
        self.options.loopback_sha256 = RUNNER.PREVIEW.digest(ROOT / BUILDER.DIAGNOSTIC / 'loopback_ublock.py')
        self.options.evidence = self.fixture.root / 'evidence'
        self.options.verify_only = True
        output = io.StringIO()
        with redirect_stdout(output), patch.object(RUNNER.os, 'waitid', None, create=True), \
             patch.object(RUNNER, 'disposable_mac_tools', side_effect=AssertionError('runtime requested')), \
             patch.object(RUNNER, 'OwnedProcess', side_effect=AssertionError('process started')):
            self.assertEqual(RUNNER.run(self.options), 0)
        self.assertEqual(json.loads(output.getvalue())['executionTarget'], 'disposable-mac')
        self.assertFalse(self.options.evidence.exists())

        self.options.verify_only = False
        with patch.dict(os.environ, {'UNRELATED': 'ignored'}), \
             patch.object(RUNNER, 'require_process_support'), patch.object(RUNNER, 'disposable_mac_tools', return_value={}), \
             patch.object(RUNNER, 'runner_tools', side_effect=AssertionError('hosted tools requested')), \
             patch.object(RUNNER, 'OwnedProcess') as launch:
            server = launch.return_value
            server.first_line.return_value = b'{"origin":"http://127.0.0.1:54321"}'
            server.finish.return_value = {'exit': 0, 'logDrained': True}
            launch.side_effect = [server, OSError('test launch refused')]
            self.assertEqual(RUNNER.run(self.options), 1)
        self.assertEqual(launch.call_count, 2)
        _, scratch, environment = launch.call_args.args
        self.assertEqual(set(environment), {'PATH', 'HOME', 'TMPDIR', 'LANG', 'ALCOVE_DISPOSABLE_MAC',
                                            'ALCOVE_DISPOSABLE_MAC_ROOT', 'ALCOVE_UBLOCK_DIAGNOSTIC_INPUT'})
        self.assertEqual(environment['ALCOVE_DISPOSABLE_MAC'], '1')
        self.assertEqual(Path(environment['ALCOVE_DISPOSABLE_MAC_ROOT']), scratch.parent)
        self.assertEqual(Path(environment['HOME']), scratch.parent / 'home')
        self.assertEqual(Path(environment['TMPDIR']), scratch.parent / 'tmp')
        self.assertEqual(Path(environment['ALCOVE_UBLOCK_DIAGNOSTIC_INPUT']), scratch / 'input.json')
        self.assertFalse(scratch.parent.exists())
        result = json.loads((self.options.evidence / 'native-diagnostic.json').read_text())
        self.assertTrue(result['bundleReverified'])
        self.assertEqual(result['executionTarget'], 'disposable-mac')
        self.assertEqual(result['diagnostic'], 'original-ublock')
        self.assertEqual(result['launchFailure'], 'test launch refused')
        self.assertIs(result['productQualified'], False)
        self.assertIs(result['diagnosticPassed'], False)

    def test_local_mode_is_explicit_and_does_not_relax_hosted_execution(self):
        self.options.local_producer = False
        with self.assertRaisesRegex(ValueError, 'approved artifact provenance'):
            self.package()
        self.assertFalse(self.options.output.exists())
        self.options.local_producer = True
        self.options.verify_only = False
        with patch.dict(os.environ, {}, clear=True), patch.object(RUNNER, 'require_process_support'), \
             patch.object(RUNNER, 'checked_bundle', side_effect=AssertionError()):
            with self.assertRaisesRegex(ValueError, 'hosted'):
                RUNNER.run(self.options)
        (self.options.sdk / 'SDKSettings.json').write_bytes(b'{"CanonicalName":"macosx27.2"}')
        with self.assertRaisesRegex(ValueError, 'Require the macOS 27.3 SDK'):
            self.package()
        self.assertFalse(self.options.output.exists())

    def test_local_provenance_cannot_be_relabelled_or_replaced(self):
        receipt = self.package()
        recipe = BUILDER.LOCAL_UBLOCK_RECIPE

        def check(local):
            RUNNER.checked_bundle(receipt, RUNNER.PREVIEW.digest(receipt), recipe, local=local)

        with self.assertRaisesRegex(ValueError, 'approved artifact provenance'):
            check(None)
        for expected in (self.local._replace(approval_sha256='0'*64), self.local._replace(app_source_commit='1'*40)):
            with self.assertRaisesRegex(ValueError, 'reviewed inputs'):
                check(expected)
        original = receipt.read_bytes()
        for field, message in (('sdkSettingsSHA256', 'compiler or SDK'), ('appSourceSHA256', 'app inputs')):
            data = json.loads(original)
            data[field] = '0' * 64
            receipt.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, message):
                check(self.local)
        receipt.write_bytes(original)
        engine = receipt.parent / (recipe.executable + '.app') / 'Contents/Resources/DerivedEngineSource'
        (engine / 'local-provenance/compiled.json').write_bytes(b'{}')
        with self.assertRaisesRegex(ValueError, 'approved pin'):
            check(self.local)


if __name__ == '__main__':
    unittest.main()
