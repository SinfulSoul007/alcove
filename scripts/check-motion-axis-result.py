import unittest
from motion_axis_result import classify_motion

class ResultChecks(unittest.TestCase):
    def result(self, failures=(), *, code=None, passes=None, timeout=False, provenance=True, **changes):
        failures = list(failures)
        motion = {'checks':37, 'failures':len(failures), **changes}
        return classify_motion((1 if failures else 0) if code is None else code,
                               timeout, 37-len(failures) if passes is None else passes,
                               failures, motion, provenance)

    def test_complete_aligned_control(self):
        self.assertEqual(self.result(), 'aligned')

    def test_motion_pixel_drift_is_observed_after_valid_setup(self):
        self.assertEqual(self.result(['FAIL: hiding keeps actual right-anchored document pixels aligned with the page boundary']), 'pixel-drift')

    def test_scaled_interior_ruler_failure_is_valid_drift(self):
        self.assertEqual(self.result(['FAIL: hiding keeps the independent horizontal ruler at its unscaled document offset']), 'pixel-drift')

    def test_reduce_motion_failure_is_not_visual_red(self):
        self.assertEqual(self.result(['FAIL: Normal sidebar motion is enabled in the disposable process']), 'invalid')

    def test_baseline_pixel_failure_cannot_establish_motion_drift(self):
        self.assertEqual(self.result(['FAIL: pinned-start keeps actual right-anchored document pixels aligned with the page boundary']), 'invalid')

    def test_drift_with_lost_dirty_document_is_invalid(self):
        self.assertEqual(self.result(['FAIL: hiding keeps actual right-anchored document pixels aligned with the page boundary',
                                      'FAIL: showing retains the original live document and unsaved draft']), 'invalid')

    def test_missing_images_source_or_native_completion_is_invalid(self):
        self.assertEqual(self.result(provenance=False), 'invalid')
        self.assertEqual(self.result(timeout=True), 'invalid')
        self.assertEqual(self.result(code=2), 'invalid')
        self.assertEqual(self.result(passes=36), 'invalid')
        self.assertEqual(self.result(checks=36), 'invalid')
        self.assertEqual(self.result(code=1), 'invalid')

if __name__ == '__main__':
    unittest.main()
