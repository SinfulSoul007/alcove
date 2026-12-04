"""Pure runtime and result contracts. This module never launches native code."""
import hashlib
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
    names=[]
    for item in images:
        if not isinstance(item,dict):return False
        name=item.get('file')
        if not isinstance(name,str) or Path(name).name!=name or not name.endswith('.png'):return False
        names.append(name)
        try:
            path=root/name
            if path.is_symlink() or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest()!=item.get('sha256'):return False
        except OSError:return False
    return len(names)==len(set(names)) and names.count('post-stream-restored.png')==1


def classify_measurement(exit_code,timed_out,passes,failures,motion,provenance_valid):
    updates=motion.get('driverUpdates',{})
    if (timed_out or not provenance_valid or exit_code!=(1 if failures else 0) or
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
