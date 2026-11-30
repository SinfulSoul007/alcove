import copy
import unittest
from QualifiedPublicationRecovery import ARTIFACT, DIGEST, REPO, REPO_ID, RUN, SIZE, SOURCE, validate_inputs

def run():
    return {'id': RUN, 'repository': {'id': REPO_ID, 'full_name': REPO},
            'head_repository': {'id': REPO_ID, 'full_name': REPO},
            'path': '.github/workflows/ci.yml', 'head_sha': SOURCE,
            'head_branch': 'feature/easel-live-captures', 'event': 'push',
            'status': 'completed', 'conclusion': 'success'}

def artifact():
    return {'id': ARTIFACT, 'name': 'Alcove-universal-unsigned-preview',
            'digest': DIGEST, 'size_in_bytes': SIZE, 'expired': False,
            'workflow_run': {'id': RUN, 'head_sha': SOURCE,
                'head_branch': 'feature/easel-live-captures',
                'repository_id': REPO_ID, 'head_repository_id': REPO_ID}}

class QualifiedPublicationRecoveryChecks(unittest.TestCase):
    def test_exact_frozen_candidate_can_publish_only_after_promotion(self):
        self.assertTrue(validate_inputs(run(), artifact(), SOURCE, SOURCE))
        with self.assertRaises(ValueError):
            validate_inputs(run(), artifact(), 'fb71e9737f139d6409767d982397d668618d7a8c', SOURCE)
        with self.assertRaises(ValueError):
            validate_inputs(run(), artifact(), SOURCE, 'a'*40)

    def test_no_other_run_or_fork_or_workflow_can_supply_the_installer(self):
        changes = [
            ('id', RUN+1), ('head_sha', 'a'*40), ('head_branch', 'main'),
            ('event', 'pull_request'), ('event', 'workflow_dispatch'),
            ('status', 'in_progress'), ('conclusion', 'failure'),
            ('path', '.github/workflows/unrelated.yml'),
            ('repository', {'id': REPO_ID+1, 'full_name': REPO}),
            ('head_repository', {'id': REPO_ID+1, 'full_name': 'someone/alcove'}),
        ]
        for key, value in changes:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                data=run();data[key]=value;validate_inputs(data, artifact(), SOURCE, SOURCE)

    def test_archive_identity_size_digest_and_origin_are_pinned(self):
        changes = [('id', ARTIFACT+1), ('name', 'different'), ('digest', 'sha256:'+'a'*64),
                   ('size_in_bytes', SIZE+1), ('expired', True), ('digest', None)]
        for key, value in changes:
            with self.subTest(key=key), self.assertRaises(ValueError):
                data=artifact();data[key]=value;validate_inputs(run(), data, SOURCE, SOURCE)
        for key,value in [('id', RUN+1),('head_sha','b'*40),('head_branch','main'),
                          ('repository_id',REPO_ID+1),('head_repository_id',REPO_ID+1)]:
            with self.subTest(origin=key), self.assertRaises(ValueError):
                data=copy.deepcopy(artifact());data['workflow_run'][key]=value
                validate_inputs(run(), data, SOURCE, SOURCE)

if __name__ == '__main__':
    unittest.main()
