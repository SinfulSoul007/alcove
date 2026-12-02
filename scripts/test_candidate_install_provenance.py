import copy
import hashlib
import io
import json
import stat
import subprocess
import unittest
import zipfile

from candidate_install_provenance import select_artifacts, read_receipt, validate_inputs
from stage_candidate_install import source_inputs

SOURCE = '6479800abd4741f4175cde2dff5f5b1166a3494e'
WORKFLOW = 'b6aad178370fa0f43db79202520010fd2bfb4435'
RUN = 46807937505
REPO = {'id': 1449823948, 'full_name': 'SinfulSoul007/alcove'}
PACKAGE = 'Alcove-diagnostic-candidate-025-46807937505-1'
RECEIPT = 'candidate-source-receipt-46807937505-1'
INPUTS = {'Sources/Browser/BrowserUI.swift': hashlib.sha256(b'owned source').hexdigest(),
          'scripts/Info.plist': hashlib.sha256(b'owned metadata').hexdigest()}


def valid_run():
    return {'id': RUN, 'run_attempt': 1, 'head_sha': WORKFLOW,
            'head_branch': 'diagnostic/package-source-025', 'event': 'push',
            'path': '.github/workflows/ci.yml', 'status': 'completed', 'conclusion': 'success',
            'repository': copy.deepcopy(REPO), 'head_repository': copy.deepcopy(REPO)}


def artifact(name, identity):
    return {'id': identity, 'name': name, 'size_in_bytes': 1000, 'digest': 'sha256:' + 'a' * 64,
            'expired': False, 'workflow_run': {'id': RUN, 'head_sha': WORKFLOW,
                'head_branch': 'diagnostic/package-source-025',
                'repository_id': REPO['id'], 'head_repository_id': REPO['id']}}


def valid_receipt():
    return {'source': SOURCE, 'inputs': copy.deepcopy(INPUTS),
            'inputsUnchanged': True, 'checkoutUnchanged': True}


def archive(entries):
    output = io.BytesIO()
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as zipped:
        for name, body in entries:
            zipped.writestr(name, body)
    blob = output.getvalue()
    return blob, {'size_in_bytes': len(blob), 'digest': 'sha256:' + hashlib.sha256(blob).hexdigest()}


class CandidateProvenanceChecks(unittest.TestCase):
    # Removing successful-run/source binding, accepting a different repository,
    # or skipping receipt authentication must turn these tests red.
    def test_selects_only_the_exact_successful_owned_build(self):
        package, receipt = artifact(PACKAGE, 1), artifact(RECEIPT, 2)
        self.assertEqual(select_artifacts(valid_run(), [receipt, package]), (package, receipt))

    def test_rejects_unfinished_or_unrelated_builds(self):
        patches = [{'status': 'in_progress'}, {'conclusion': 'failure'}, {'event': 'pull_request'},
                   {'id': RUN + 1}, {'run_attempt': 2}, {'head_sha': SOURCE},
                   {'head_branch': 'main'}, {'path': '.github/workflows/release.yml'},
                   {'repository': {'id': 9, 'full_name': REPO['full_name']}},
                   {'head_repository': {'id': 9, 'full_name': REPO['full_name']}},
                   {'repository': {'id': REPO['id'], 'full_name': 'someone/alcove'}}]
        for patch in patches:
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                select_artifacts(dict(valid_run(), **patch), [artifact(PACKAGE, 1), artifact(RECEIPT, 2)])

    def test_rejects_duplicate_missing_and_release_named_artifacts(self):
        p, r = artifact(PACKAGE, 1), artifact(RECEIPT, 2)
        for items in [[p], [p, r, copy.deepcopy(p)], [p, dict(r, id=1)],
                      [dict(p, name='Alcove-universal-unsigned-preview'), r]]:
            with self.subTest(items=items), self.assertRaises(ValueError):
                select_artifacts(valid_run(), items)

    def test_rejects_stale_unbounded_or_foreign_artifacts(self):
        patches = [{'expired': True}, {'size_in_bytes': 0}, {'size_in_bytes': True},
                   {'size_in_bytes': 1024 ** 3 + 1}, {'digest': 'sha256:not-a-checksum'}, {'id': 0}]
        for name in ['id', 'repository_id', 'head_repository_id']:
            origin = copy.deepcopy(artifact(PACKAGE, 1)['workflow_run']); origin[name] += 1
            patches.append({'workflow_run': origin})
        for name, value in [('head_sha', SOURCE), ('head_branch', 'main')]:
            origin = copy.deepcopy(artifact(PACKAGE, 1)['workflow_run']); origin[name] = value
            patches.append({'workflow_run': origin})
        for patch in patches:
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                select_artifacts(valid_run(), [dict(artifact(PACKAGE, 1), **patch), artifact(RECEIPT, 2)])

    def test_reads_a_digest_authenticated_single_receipt(self):
        expected = valid_receipt()
        blob, metadata = archive([('input-receipt.json', json.dumps(expected))])
        self.assertEqual(read_receipt(blob, metadata), expected)

    def test_rejects_mismatched_receipt_bytes(self):
        blob, metadata = archive([('input-receipt.json', json.dumps(valid_receipt()))])
        for changed in [dict(metadata, size_in_bytes=len(blob) + 1),
                        dict(metadata, digest='sha256:' + '0' * 64)]:
            with self.subTest(metadata=changed), self.assertRaises(ValueError):
                read_receipt(blob, changed)

    def test_rejects_unsafe_or_extra_receipt_members(self):
        symlink = zipfile.ZipInfo('input-receipt.json'); symlink.create_system = 3
        symlink.external_attr = (stat.S_IFLNK | 0o777) << 16
        variants = [[('../input-receipt.json', '{}')], [('/input-receipt.json', '{}')],
                    [('input-receipt.json', '{}'), ('extra', 'unrelated')],
                    [(symlink, '/tmp/unrelated')], [('input-receipt.json', b' ' * (2 * 1024 ** 2 + 1))],
                    [('input-receipt.json', '[]')]]
        for entries in variants:
            blob, metadata = archive(entries)
            with self.subTest(entries=[str(e[0]) for e in entries]), self.assertRaises(ValueError):
                read_receipt(blob, metadata)

    def test_requires_the_exact_tracked_input_set_and_source(self):
        self.assertEqual(validate_inputs(valid_receipt(), INPUTS), SOURCE)
        changed = dict(INPUTS); changed['Sources/Browser/BrowserUI.swift'] = '0' * 64
        patches = [{'source': WORKFLOW}, {'inputsUnchanged': False}, {'inputsUnchanged': 1},
                   {'checkoutUnchanged': False}, {'checkoutUnchanged': 'true'}, {'inputs': {}},
                   {'inputs': changed}, {'inputs': dict(INPUTS, extra='a' * 64)}]
        for patch in patches:
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                validate_inputs(dict(valid_receipt(), **patch), INPUTS)

    def test_hashes_all_files_from_the_pinned_git_commit(self):
        inputs = source_inputs()
        self.assertIsInstance(inputs, dict)
        paths = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', SOURCE], text=True).splitlines()
        self.assertEqual(set(inputs), set(paths))
        for name in ['Sources/Browser/BrowserUI.swift', 'scripts/Info.plist', '.github/workflows/ci.yml']:
            actual = subprocess.check_output(['git', 'show', SOURCE + ':' + name])
            self.assertEqual(inputs[name], hashlib.sha256(actual).hexdigest())


if __name__ == '__main__':
    unittest.main()
