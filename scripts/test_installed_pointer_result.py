import copy
import unittest
from run_installed_pointer import classify_result


def setup():
    return {'checks': 33, 'failed': 0, 'keyProviderInjected': False, 'appArgumentsInjected': False,
            'version': '0.25.0', 'build': '37', 'bundleID': 'dev.openbrowser.mac'}


def complete():
    return {'checks': 13, 'expectedChecks': 13, 'complete': True, 'phase': 'complete',
            'qualifiedFullscreenSetup': True, 'escapeReturnObserved': True,
            'ownedAppsTerminated': True, 'controllerSetsWindowSize': False,
            'nativePresenterReady': True, 'preEntryReady': True, 'escapeRoute': 'pid',
            'observations': {'escapeDispatch': {'route': 'pid', 'nativePresenterID': 91,
                                              'foregroundGuarded': True}}}


LOG = '\n'.join(['PASS: setup'] * 33 + ['INPUT PASS: pointer'] * 13)


class InstalledPointerResultChecks(unittest.TestCase):
    def classify(self, probe=None, **change):
        values = dict(probe=complete() if probe is None else probe, setup=setup(), log=LOG,
                      native_exit=0, timed_out=False, inputs_unchanged=True, cleanup_clean=True)
        values.update(change)
        return classify_result(**values)

    def test_requires_all_independent_setup_and_probe_results_for_qualification(self):
        self.assertEqual(self.classify(), 'qualified')
        for change in [dict(checks=12), dict(complete=False), dict(escapeReturnObserved=False),
                       dict(controllerSetsWindowSize=True), dict(ownedAppsTerminated=False)]:
            with self.subTest(change=change):
                self.assertNotEqual(self.classify(dict(complete(), **change)), 'qualified')
        self.assertNotEqual(self.classify(log=LOG.replace('INPUT PASS:', 'other:', 1)), 'qualified')
        self.assertNotEqual(self.classify(setup=dict(setup(), checks=32)), 'qualified')

    def test_unready_native_presenter_cannot_qualify_even_if_dom_exited(self):
        for change in [dict(nativePresenterReady=False), dict(nativePresenterReady=None)]:
            with self.subTest(change=change):
                self.assertNotEqual(self.classify(dict(complete(), **change)), 'qualified')

    def test_missing_fresh_preentry_readiness_cannot_qualify_or_create_a_frame_return_failure(self):
        for ready in [False, None]:
            with self.subTest(ready=ready):
                self.assertNotEqual(self.classify(dict(complete(), preEntryReady=ready)), 'qualified')
                probe = dict(complete(), preEntryReady=ready, checks=10, complete=False, phase='return-stability',
                             failureDomain='return-stability-timeout', returnFailureKind='window-frame',
                             observations=dict(complete()['observations'], returnSample={'framesAvailable': True, 'frameMatch': False}))
                self.assertNotEqual(self.classify(probe, native_exit=1), 'window-return-failure')

    def test_escape_dispatch_requires_matching_route_owned_presenter_and_foreground_guard(self):
        for change in [dict(route='hid'), dict(route='unknown'), dict(nativePresenterID=0),
                       dict(nativePresenterID=True), dict(foregroundGuarded=False)]:
            probe = complete()
            probe['observations']['escapeDispatch'].update(change)
            with self.subTest(change=change):
                self.assertNotEqual(self.classify(probe), 'qualified')

    def test_detects_only_a_specific_observed_frame_failure_after_escape_return(self):
        probe = dict(complete(), checks=10, complete=False, phase='return-stability',
                     failureDomain='return-stability-timeout', returnFailureKind='window-frame',
                     observations=dict(complete()['observations'], returnSample={'framesAvailable': True, 'frameMatch': False}))
        self.assertEqual(self.classify(probe, native_exit=1), 'window-return-failure')
        for change in [dict(escapeReturnObserved=False), dict(checks=9), dict(phase='escape-input'),
                       dict(failureDomain='transport-or-helper-error'), dict(returnFailureKind='viewport')]:
            with self.subTest(change=change):
                self.assertNotEqual(self.classify(dict(probe, **change), native_exit=1), 'window-return-failure')

    def test_missing_frame_observations_are_not_a_frame_contract_red(self):
        probe = dict(complete(), checks=10, complete=False, phase='return-stability',
                     failureDomain='return-stability-timeout', returnFailureKind='window-frame',
                     observations=dict(complete()['observations'], returnSample={'framesAvailable': False, 'frameMatch': False}))
        self.assertNotEqual(self.classify(probe, native_exit=1), 'window-return-failure')

    def test_timeout_changed_inputs_and_forced_cleanup_never_qualify(self):
        for change in [dict(timed_out=True), dict(inputs_unchanged=False), dict(cleanup_clean=False), dict(native_exit=-9)]:
            with self.subTest(change=change):
                self.assertNotEqual(self.classify(**change), 'qualified')

    def test_setup_and_native_escape_failure_cannot_be_called_window_return_red(self):
        probe = dict(complete(), checks=9, complete=False, phase='escape-input', escapeReturnObserved=False,
                     failureDomain='condition-timeout', returnFailureKind='window-frame')
        self.assertEqual(self.classify(probe, native_exit=1), 'setup-or-input-failure')


if __name__ == '__main__':
    unittest.main()
