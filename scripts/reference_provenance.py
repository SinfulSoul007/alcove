import hashlib
from pathlib import Path
import stat

def observed_hash(path):
    try:
        path=Path(path)
        if not stat.S_ISREG(path.lstat().st_mode):return None
        result=hashlib.sha256()
        with path.open('rb') as source:
            while chunk:=source.read(1024*1024):result.update(chunk)
        return result.hexdigest()
    except OSError:
        return None

def snapshot(expected_inputs, owner, owner_hash):
    observed={str(path):observed_hash(path) for path in expected_inputs}
    after=observed_hash(owner)
    return dict(inputsUnchanged=all(observed[str(path)]==digest for path,digest in expected_inputs.items()) and after==owner_hash,
                observedInputs=observed,ownerAfterSHA256=after)
