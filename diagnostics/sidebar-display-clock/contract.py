"""Pure runtime and result contracts. This module never launches native code."""
import hashlib
import math
from collections import Counter
from pathlib import Path


def runtime_allowed(environment,system,machine,major,sdk):
    return (environment.get('GITHUB_ACTIONS')=='true' and
            environment.get('RUNNER_ENVIRONMENT')=='github-hosted' and
            environment.get('RUNNER_OS')=='macOS' and system=='Darwin' and
            machine=='arm64' and major==26 and sdk=='26.5')


def validate_images(root,motion):
    images=motion.get('images',[])
    if (motion.get('allRecordedFramesRetained') is not True or
            not isinstance(images,list) or not images or
            len(images)!=motion.get('retainedStreamFrames',-2)+1):return False
    frames=motion.get('frames')
    if not isinstance(frames,list):return False
    required={'pinned-start','hiding','showing'}
    def identity(row):
        if not isinstance(row,dict):return None
        phase=row.get('phase');stamp=row.get('presentationTime')
        if phase not in required or not isinstance(stamp,(int,float)) or isinstance(stamp,bool) or not math.isfinite(stamp):return None
        return (phase,stamp)
    rows=[row for row in frames if isinstance(row,dict) and row.get('phase')!='idle']
    expected=[identity(row) for row in rows]
    if not expected or None in expected or {phase for phase,_ in expected}!=required:return False
    names=[];actual=[];stills=0
    for item in images:
        if not isinstance(item,dict):return False
        name=item.get('file')
        if not isinstance(name,str) or Path(name).name!=name or not name.endswith('.png'):return False
        names.append(name)
        if name=='post-stream-restored.png':
            if item.get('phase')!='post-stream-restored':return False
            stills+=1
        else:
            pair=identity(item)
            if pair is None:return False
            actual.append(pair)
        try:
            path=root/name
            if path.is_symlink() or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest()!=item.get('sha256'):return False
        except OSError:return False
    return len(names)==len(set(names)) and stills==1 and Counter(actual)==Counter(expected)


def classify_measurement(exit_code,timed_out,passes,failures,motion,provenance_valid):
    updates=motion.get('driverUpdates',{})
    completions=motion.get('driverCompletions',{})
    elapsed=motion.get('driverElapsed',{})
    expected_completion='display-link' if motion.get('driver')=='display-clock' else 'per-tick'
    if not all(isinstance(value,dict) for value in (updates,completions,elapsed)):return 'invalid'
    clock_complete=all(completions.get(phase)==expected_completion and isinstance(elapsed.get(phase),(int,float)) and
                       math.isfinite(elapsed[phase]) and .279<=elapsed[phase]<=.35 for phase in ('hiding','showing'))
    if (timed_out or not clock_complete or not provenance_valid or exit_code!=(1 if failures else 0) or
            passes+len(failures)!=39 or motion.get('checks')!=39 or motion.get('failures')!=len(failures) or
            motion.get('driver') not in ('per-tick','display-clock') or
            motion.get('mode') not in ('coupled','translation','resize') or
            motion.get('curve')!='linear' or motion.get('duration')!=.28 or
            motion.get('allRecordedFramesRetained') is not True or
            motion.get('permissionsRequested') is not False or motion.get('screenRecordingStateUnchanged') is not True or
            any(not isinstance(updates.get(phase),int) or updates[phase]<3 for phase in ('hiding','showing'))):return 'invalid'
    suffixes=(
        'paints the owned page through its actual right boundary in every compositor frame',
        'paints the owned page through its fixed bottom inset in every compositor frame',
        'keeps actual right-anchored document pixels aligned with the page boundary',
        'keeps actual bottom-anchored document pixels aligned with the page boundary',
        'keeps the independent horizontal ruler at its unscaled document offset',
        'settles with both actual document markers at their independently calibrated boundaries',
    )
    allowed={f'FAIL: {phase} {suffix}' for phase in ('hiding','showing') for suffix in suffixes}
    if any(failure not in allowed for failure in failures):return 'invalid'
    return 'pixel-red' if failures else 'aligned'
