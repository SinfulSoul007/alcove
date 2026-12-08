"""Read-only inventory of a disposable macOS Chromium build runner."""

import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


TOOLS = ('git', 'python', 'python3', 'cmake', 'ninja', 'autoninja', 'gclient', 'gn')
XCRUN = '/usr/bin/xcrun'
METAL_SOURCE = b"""#include <metal_stdlib>
using namespace metal;

kernel void alcove_readiness(device uint *output [[buffer(0)]],
                             uint index [[thread_position_in_grid]]) {
    if (index == 0) output[0] = 1;
}
"""


def clipped(value):
    text = value.decode('utf-8', errors='replace') if isinstance(value, bytes) else (value or '')
    return text.strip()[:4096]


def probe(*args, cwd=None, timeout=12):
    try:
        result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, encoding='utf-8',
                                errors='replace', timeout=timeout, check=False)
    except subprocess.TimeoutExpired as error:
        return {'command': list(args), 'exit': None, 'status': 'timeout', 'timeoutSeconds': timeout,
                'stdout': clipped(error.stdout), 'stderr': clipped(error.stderr)}
    except OSError as error:
        return {'command': list(args), 'exit': None, 'status': 'could-not-start',
                'error': clipped(str(error)), 'stdout': '', 'stderr': ''}
    return {'command': list(args), 'exit': result.returncode, 'status': 'exited',
            'stdout': clipped(result.stdout), 'stderr': clipped(result.stderr)}


def probe_integer(result):
    value = result['stdout']
    return int(value) if result['exit'] == 0 and re.fullmatch(r'[0-9]+', value) else None


def filesystem(path):
    df = probe('/bin/df', '-P', str(path))
    lines = df['stdout'].splitlines()
    parts = lines[-1].split(None, 5) if len(lines) >= 2 else []
    info = {'type': None, 'dfExit': df['exit'], 'diskutilExit': None}
    if df['exit'] != 0 or len(parts) != 6 or not parts[5].startswith('/'):
        return info
    try:
        result = subprocess.run(('/usr/sbin/diskutil', 'info', '-plist', parts[5]),
                                capture_output=True, timeout=12, check=False)
        info['diskutilExit'] = result.returncode
        if result.returncode == 0:
            metadata = plistlib.loads(result.stdout)
            kind = metadata.get('FilesystemType') if isinstance(metadata, dict) else None
            if isinstance(kind, str) and re.fullmatch(r'[a-zA-Z0-9_.-]{1,32}', kind):
                info['type'] = kind
    except (OSError, subprocess.TimeoutExpired, ValueError, plistlib.InvalidFileException):
        pass
    return info


def disk(path):
    usage = shutil.disk_usage(path)
    stats = os.statvfs(path)
    return {'path': str(path), 'totalBytes': usage.total, 'freeBytes': usage.free, 'usedBytes': usage.used,
            'statvfsBlockBytes': stats.f_frsize, 'statvfsAvailableBlocks': stats.f_bavail,
            'statvfsAvailableBytes': stats.f_bavail * stats.f_frsize,
            'device': path.stat().st_dev, 'filesystem': filesystem(path)}


def free_memory(result):
    if result['exit'] != 0:
        return None
    page_size = re.search(r'page size of (\d+) bytes', result['stdout'])
    free_pages = re.search(r'^Pages free:\s*(\d+)\.', result['stdout'], re.M)
    return int(page_size.group(1)) * int(free_pages.group(1)) if page_size and free_pages else None


def metal_probe(evidence_directory):
    result = {'sourceSHA256': hashlib.sha256(METAL_SOURCE).hexdigest(),
              'link': {'status': 'skipped-no-compiled-air', 'exit': None},
              'library': {'bytes': None, 'magic': None, 'sha256': None, 'retainedFile': None}, 'outputExecuted': False}
    with tempfile.TemporaryDirectory(prefix='owned-metal-', dir=evidence_directory) as scratch:
        folder = Path(scratch)
        (folder / 'owned.metal').write_bytes(METAL_SOURCE)
        result['compile'] = probe(XCRUN, '--sdk', 'macosx', 'metal', '-c', 'owned.metal', '-o', 'owned.air',
                                  cwd=folder, timeout=30)
        intermediate = folder / 'owned.air'
        if result['compile']['exit'] != 0 or not intermediate.is_file() or intermediate.stat().st_size == 0:
            return result
        result['link'] = probe(XCRUN, '--sdk', 'macosx', 'metallib', 'owned.air', '-o', 'owned.metallib',
                               cwd=folder, timeout=30)
        artifact = folder / 'owned.metallib'
        if artifact.is_file():
            size = artifact.stat().st_size
            result['library']['bytes'] = size
            if 4 <= size <= 1024 * 1024:
                data = artifact.read_bytes()
                result['library']['magic'] = data[:4].decode('ascii', errors='replace')
                result['library']['sha256'] = hashlib.sha256(data).hexdigest()
                if result['link']['exit'] == 0 and data.startswith(b'MTLB'):
                    retained = evidence_directory / 'owned-probe.metallib'
                    with retained.open('xb') as output:
                        output.write(data)
                    result['library']['retainedFile'] = retained.name
    return result


def collect(workspace, temporary, environ):
    os_probe = probe('/usr/bin/sw_vers', '-productVersion')
    sdk_probe = probe(XCRUN, '--sdk', 'macosx', '--show-sdk-version')
    xcode_probe = probe('/usr/bin/xcodebuild', '-version')
    system, architecture = platform.system(), platform.machine()
    xcode_lines = xcode_probe['stdout'].splitlines()
    qualification = {
        'githubActions': environ.get('GITHUB_ACTIONS') == 'true',
        'githubHosted': environ.get('RUNNER_ENVIRONMENT') == 'github-hosted',
        'manualDispatch': environ.get('GITHUB_EVENT_NAME') == 'workflow_dispatch',
        'darwinArm64': system == 'Darwin' and architecture == 'arm64',
        'macOS26': os_probe['exit'] == 0 and os_probe['stdout'].split('.', 1)[0] == '26',
        'sdk26_5': sdk_probe['exit'] == 0 and sdk_probe['stdout'] == '26.5',
        'xcode26_5': xcode_probe['exit'] == 0 and xcode_lines[:1] == ['Xcode 26.5'],
    }
    report = {
        'schema': 1,
        'scope': 'Runner and tool inventory with an owned Metal compile/link probe. No engine build or GPU execution.',
        'source': environ.get('GITHUB_SHA'),
        'qualifiedHostedRunner': all(qualification.values()),
        'qualification': qualification,
        'runtime': {
            'system': system, 'architecture': architecture, 'macOS': os_probe,
            'xcode': xcode_probe, 'macOSSDK': sdk_probe, 'pythonVersion': sys.version,
            'developerDirectory': environ.get('DEVELOPER_DIR'),
        },
    }
    if not report['qualifiedHostedRunner']:
        return report

    located = {name: shutil.which(name) for name in TOOLS}
    report['runtime']['macOSSDKPath'] = probe(XCRUN, '--sdk', 'macosx', '--show-sdk-path')
    memory = probe('/usr/sbin/sysctl', '-n', 'hw.memsize')
    vm = probe('/usr/bin/vm_stat')
    logical = probe('/usr/sbin/sysctl', '-n', 'hw.logicalcpu')
    physical = probe('/usr/sbin/sysctl', '-n', 'hw.physicalcpu')
    checkout_disk = disk(workspace)
    temporary_disk = disk(temporary.parent)
    report.update({
        'disk': {'checkout': checkout_disk, 'runnerTemporary': temporary_disk,
                 'sameDevice': checkout_disk['device'] == temporary_disk['device']},
        'memory': {'totalBytes': probe_integer(memory), 'freePageBytes': free_memory(vm),
                   'totalProbe': memory, 'vmStat': vm},
        'cpu': {'logical': probe_integer(logical), 'physical': probe_integer(physical),
                'pythonCpuCount': os.cpu_count(), 'logicalProbe': logical, 'physicalProbe': physical},
        'toolPaths': located,
        'gitVersion': probe(located['git'], '--version') if located['git'] else None,
        'xcodeToolLookup': {
            name: probe(XCRUN, '--sdk', 'macosx', '--find', name) for name in ('metal', 'metallib')
        },
        'ownedMetal': metal_probe(temporary),
    })
    return report


def main():
    if len(sys.argv) != 2:
        sys.exit('Usage: hosted_engine_environment.py EVIDENCE_DIRECTORY')
    output = Path(sys.argv[1])
    report = collect(Path.cwd(), output, os.environ)
    (output / 'environment.json').write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    if not report['qualifiedHostedRunner']:
        missing = ', '.join(name for name, value in report['qualification'].items() if not value)
        sys.exit('Hosted runner qualification failed (' + missing + ')')


if __name__ == '__main__':
    main()
