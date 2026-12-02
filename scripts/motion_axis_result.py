"""Interpret completed diagnostic data; never launch native code."""
def classify_motion(native_exit, timed_out, passes, failures, motion, provenance_valid):
    flow_complete = (not timed_out and native_exit == (1 if failures else 0) and
                     passes + len(failures) == 37 and motion.get('checks') == 37 and
                     motion.get('failures') == len(failures) and provenance_valid)
    if not flow_complete:
        return 'invalid'
    pixel_suffixes = (
        'paints the owned page through its actual right boundary in every compositor frame',
        'paints the owned page through its fixed bottom inset in every compositor frame',
        'keeps actual right-anchored document pixels aligned with the page boundary',
        'keeps actual bottom-anchored document pixels aligned with the page boundary',
        'keeps the independent horizontal ruler at its unscaled document offset',
        'settles with both actual document markers at their independently calibrated boundaries',
    )
    allowed = {f'FAIL: {phase} {suffix}' for phase in ('hiding','showing') for suffix in pixel_suffixes}
    if any(failure not in allowed for failure in failures):
        return 'invalid'
    return 'pixel-drift' if failures else 'aligned'
