"""Evidence classification and accidental host-execution guard for this probe."""

def runtime_allowed(env, version, architecture):
    return (env.get('GITHUB_ACTIONS') == 'true' and env.get('RUNNER_ENVIRONMENT') == 'github-hosted'
        and env.get('RUNNER_OS') == 'macOS' and architecture == 'arm64'
        and version.split('.')[0] == '26'
        and env.get('DEVELOPER_DIR') == '/Applications/Xcode_26.5.app/Contents/Developer')

def classify(record):
    if any(record.get(k) is not True for k in ['inputsUnchanged', 'imagesAuthenticated',
        'allMeasuredFramesRetained', 'ownedCapture', 'privacyPreserved']): return 'invalid'
    if record.get('timedOut') is not False or record.get('checks') != 43: return 'invalid'
    failures = record.get('failures')
    if not isinstance(failures, list) or any(not isinstance(x, str) for x in failures): return 'invalid'
    if len(set(failures)) != len(failures) or record.get('reportedFailures') != len(failures): return 'invalid'
    if record.get('passes') != 43 - len(failures): return 'invalid'
    if record.get('nativeExit') != (1 if failures else 0): return 'invalid'
    allowed = {
        f'FAIL: {phase} {predicate}'
        for phase in ['hiding', 'showing']
        for predicate in [
            'paints the owned page through its actual right boundary in every compositor frame',
            'paints the owned page through its fixed bottom inset in every compositor frame',
            'keeps actual right-anchored document pixels aligned with the page boundary',
            'keeps actual bottom-anchored document pixels aligned with the page boundary',
            'keeps an independent distant ruler at its unscaled document offset']
    }
    if any(f not in allowed for f in failures): return 'invalid'
    return 'pixel-red' if failures else 'pass'

def compare(control, isolated):
    if control == 'invalid' or isolated == 'invalid': return 'inconclusive'
    if control == 'pixel-red' and isolated == 'pass': return 'supported'
    if isolated == 'pixel-red': return 'candidate-red'
    return 'control-not-reproduced'
