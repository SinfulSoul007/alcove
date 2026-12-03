"""Keep failed native observations inspectable; never turn missing evidence into success."""
from pathlib import Path
import hashlib
import json
import subprocess


def observations(folder):
    folder=Path(folder)
    errors=[]
    def read(name):
        try:
            data=json.loads((folder/name).read_text())
            if not isinstance(data,dict):raise ValueError('expected JSON object')
            return data
        except (OSError,ValueError) as error:
            errors.append(f'{name}: {type(error).__name__}: {error}')
            return {}
    data=read('discovery.json')
    details=read('cleanup.json')
    images=data.get('images')
    authenticated=isinstance(images,list) and 0<len(images)<=64
    if not authenticated:errors.append('discovery.json: missing or invalid images')
    for item in images if isinstance(images,list) and len(images)<=64 else []:
        try:
            if not isinstance(item,dict):raise ValueError('image is not an object')
            name=item.get('file')
            if not isinstance(name,str) or not name or Path(name).name!=name or name in ('.','..'):
                raise ValueError('image path is not an owned basename')
            path=folder/name
            if path.is_symlink():raise ValueError('image is a symlink')
            digest=hashlib.sha256(path.read_bytes()).hexdigest()
            if digest!=item.get('sha256'):raise ValueError('image digest mismatch')
        except (OSError,ValueError) as error:
            authenticated=False
            errors.append(f'image {item!r}: {type(error).__name__}: {error}')
    return dict(data=data,cleanupDetails=details,imagesAuthenticated=authenticated,errors=errors)


def run_cleanup(command,env,timeout):
    try:
        result=subprocess.run(command,env=env,capture_output=True,text=True,timeout=timeout)
        return dict(exit=result.returncode,log=result.stdout+result.stderr,
                    errors=[] if result.returncode==0 else [f'cleanup exit {result.returncode}'])
    except subprocess.TimeoutExpired as error:
        # subprocess.run has killed and waited for its direct child before raising.
        output=(error.stdout or b'')+(error.stderr or b'')
        if isinstance(output,bytes):output=output.decode(errors='replace')
        return dict(exit=None,log=output,errors=['cleanup timeout; helper reaped; app termination unqualified'])
    except OSError as error:
        return dict(exit=None,log='',errors=[f'cleanup launch: {type(error).__name__}: {error}'])
