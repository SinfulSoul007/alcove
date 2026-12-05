"""Strict classification; original retention and runtime contracts are reused unchanged."""
import importlib.util
import math
from pathlib import Path

_old=Path(__file__).resolve().parents[1]/'sidebar-display-clock'/'contract.py'
_spec=importlib.util.spec_from_file_location('original_sidebar_contract',_old)
_original=importlib.util.module_from_spec(_spec);_spec.loader.exec_module(_original)
runtime_allowed=_original.runtime_allowed
validate_images=_original.validate_images

def select_sdk(compile_only,override,selected,pinned_default):
    # Runtime compiles with the selected, independently qualified developer tree.
    # The CLT fallback is exclusively for compile-only work on the host.
    return override or (pinned_default if compile_only and pinned_default else selected)

def finite(value):return isinstance(value,(int,float)) and not isinstance(value,bool) and math.isfinite(value)

def classify(code,timed_out,passes,failures,motion,provenance):
    driver=motion.get('driver');pattern=motion.get('pattern')
    if driver not in ('per-tick','compositor-frame') or pattern not in ('flat','pattern'):return 'invalid'
    candidate=driver=='compositor-frame'
    count=39+(2 if candidate else 0)+(3 if pattern=='pattern' else 0)
    if (timed_out or not provenance or code!=(1 if failures else 0) or passes+len(failures)!=count or
        motion.get('checks')!=count or motion.get('failures')!=len(failures) or motion.get('mode')!='coupled' or
        motion.get('curve')!='linear' or motion.get('duration')!=.28 or motion.get('allRecordedFramesRetained') is not True or
        motion.get('permissionsRequested') is not False or motion.get('screenRecordingStateUnchanged') is not True):return 'invalid'
    if candidate:
        warmup=motion.get('warmup')
        if (not isinstance(warmup,dict) or warmup.get('applicable') is not True or warmup.get('valid') is not True or
            warmup.get('imageRetained') is not False or not finite(warmup.get('milliseconds')) or warmup['milliseconds']<0):return 'invalid'
    maps=['driverUpdates','driverElapsed','driverCompletions']+(['preparationMs','fallbacks','physicalRequests','liveSizeChanges'] if candidate else [])
    if any(not isinstance(motion.get(key),dict) for key in maps):return 'invalid'
    for phase in ('hiding','showing'):
        updates=motion.get('driverUpdates',{}).get(phase)
        elapsed=motion.get('driverElapsed',{}).get(phase)
        completion=motion.get('driverCompletions',{}).get(phase)
        if (not isinstance(updates,int) or isinstance(updates,bool) or updates<3 or not finite(elapsed) or not .279<=elapsed<=.35 or
            completion!=('display-link' if candidate else 'per-tick')):return 'invalid'
        if candidate:
            prep=motion.get('preparationMs',{}).get(phase)
            if (not finite(prep) or not 0<=prep<50 or motion.get('fallbacks',{}).get(phase) is not False or
                type(motion.get('physicalRequests',{}).get(phase)) is not int or motion['physicalRequests'][phase]!=1 or
                type(motion.get('liveSizeChanges',{}).get(phase)) is not int or motion['liveSizeChanges'][phase]!=1):return 'invalid'
    suffixes=(
        'paints the owned page through its actual right boundary in every compositor frame',
        'paints the owned page through its fixed bottom inset in every compositor frame',
        'keeps actual right-anchored document pixels aligned with the page boundary',
        'keeps actual bottom-anchored document pixels aligned with the page boundary',
        'keeps the independent horizontal ruler at its unscaled document offset',
        'settles with both actual document markers at their independently calibrated boundaries',
        'keeps responsive pattern pixels across the actual document width',
    )
    allowed={f'FAIL: {phase} {suffix}' for phase in ('hiding','showing') for suffix in suffixes}
    if any(f not in allowed for f in failures):return 'invalid'
    return 'pixel-red' if failures else 'aligned'
