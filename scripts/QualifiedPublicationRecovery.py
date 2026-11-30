"""One-time publication of the frozen 0.23 candidate after promotion to main.

Historical CI provenance is retained as feature-branch provenance. The normal
release_package.eligible_run branch policy is never changed or impersonated.
"""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
from release_package import eligible_artifact, github_api, stage_artifact

REPO = 'SinfulSoul007/alcove'
REPO_ID = 1449823948
SOURCE = '6f66c25ece95be9d7be678a61349e9ffd2c30983'
RUN = 46307822158
ARTIFACT = 15334968838
DIGEST = 'sha256:f20a480e2d2a0449b1173b0288e5f392167d1845d75a9ae9280bf648731962b8'
SIZE = 23585074
TAG = 'v0.23.0-preview.1'
RECOVERY_TAG = 'v0.23.0-preview.recovery.1'
VERSION = '0.23.0'

def validate_inputs(run, artifact, main_commit, tag_commit):
    def own_repository(value):
        return (isinstance(value, dict) and value.get('id') == REPO_ID
                and isinstance(value.get('full_name'), str)
                and value['full_name'].lower() == REPO.lower())
    if main_commit != SOURCE or tag_commit != SOURCE:
        raise ValueError('The exact frozen release source must be both current main and the product tag')
    if not (run.get('id') == RUN and own_repository(run.get('repository'))
            and own_repository(run.get('head_repository'))
            and run.get('path') == '.github/workflows/ci.yml'
            and run.get('head_sha') == SOURCE
            and run.get('head_branch') == 'feature/easel-live-captures'
            and run.get('event') == 'push' and run.get('status') == 'completed'
            and run.get('conclusion') == 'success'):
        raise ValueError('Only the recorded successful own-repository CI execution is authorized')
    if not (eligible_artifact(artifact, run) and artifact.get('id') == ARTIFACT
            and artifact.get('digest') == DIGEST and artifact.get('size_in_bytes') == SIZE):
        raise ValueError('The exact recorded installer archive and original CI provenance are required')
    return True

def api(path):
    return json.loads(github_api('repos/'+REPO+'/'+path, stdout=subprocess.PIPE).stdout)

def product_tag_commit():
    obj = api('git/ref/tags/'+TAG)['object']
    for _ in range(3):
        if obj['type'] == 'commit':
            return obj['sha']
        if obj['type'] != 'tag':
            break
        obj = api('git/tags/'+obj['sha'])['object']
    raise ValueError('The product tag does not resolve to one bounded commit')

def main():
    if (os.environ.get('GITHUB_REPOSITORY') != REPO
            or os.environ.get('GITHUB_EVENT_NAME') != 'workflow_dispatch'
            or os.environ.get('GITHUB_REF') != 'refs/tags/'+RECOVERY_TAG):
        raise ValueError('Run this one-time publisher only from its protected recovery tag')
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    if head != os.environ.get('GITHUB_SHA'):
        raise ValueError('The checked helper differs from its dispatched revision')
    changed = set(subprocess.check_output(['git', 'diff', '--name-only', SOURCE, head], text=True).splitlines())
    allowed = {'.github/workflows/ci.yml', 'scripts/QualifiedPublicationRecovery.py',
               'scripts/QualifiedPublicationRecoveryChecks.py'}
    if changed != allowed:
        raise ValueError('The recovery revision must change only its three publication helper files')
    main_ref = api('git/ref/heads/main')['object']
    if main_ref['type'] != 'commit':
        raise ValueError('Expected a normal main commit')
    run = api('actions/runs/'+str(RUN))
    artifact = api('actions/artifacts/'+str(ARTIFACT))
    validate_inputs(run, artifact, main_ref['sha'], product_tag_commit())
    info = plistlib.loads(subprocess.check_output(['git', 'show', SOURCE+':scripts/Info.plist']))
    if (info['CFBundleShortVersionString'] != VERSION or info['CFBundleVersion'] != '35'
            or info['AlcoveReleaseTag'] != TAG):
        raise ValueError('The frozen source does not declare this exact product release')
    with tempfile.TemporaryDirectory(prefix='alcove-qualified-publication-') as directory:
        archive = Path(directory)/'artifact.zip'
        with archive.open('xb') as output:
            github_api('repos/'+REPO+'/actions/artifacts/'+str(ARTIFACT)+'/zip', stdout=output)
        stage_artifact(archive, artifact, VERSION, Path('dist'))
    proof = {'source': SOURCE, 'productTag': TAG, 'currentMain': main_ref['sha'],
             'originalCIRun': RUN, 'originalCIBranch': run['head_branch'],
             'artifact': ARTIFACT, 'artifactDigest': DIGEST, 'artifactBytes': SIZE,
             'scope': 'One-time publication after exact source promotion to main. Historical CI provenance is unchanged; normal branch eligibility is unchanged. Complete recorded archive bytes are authenticated before staging.'}
    Path('.build').mkdir(exist_ok=True)
    Path('.build/qualified-publication.json').write_text(json.dumps(proof, indent=2)+'\n')
    print('Authenticated frozen source on main and product tag; staged exact previously qualified installers')

if __name__ == '__main__':
    main()
