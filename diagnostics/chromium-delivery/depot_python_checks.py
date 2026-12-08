"""Offline coverage for the production pinned depot Python provisioner."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


DRIVER = Path(__file__).resolve().parents[2] / 'scripts/build-hosted-derived-engine.py'
spec = importlib.util.spec_from_file_location('depot_bootstrap_fixture', DRIVER)
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)


class DepotBootstrapChecks(unittest.TestCase):
    def setUp(self):
        holder = tempfile.TemporaryDirectory()
        self.addCleanup(holder.cleanup)
        root = Path(holder.name).resolve()
        evidence = root / 'evidence'
        evidence.mkdir()
        self.builder = engine.Builder(root / 'work', evidence, 'full')
        self.builder.depot.mkdir()
        self.relative = Path(engine.DEPOT_PYTHON_BOOTSTRAP) / 'python3/bin'
        self.expected = engine.DEPOT_PYTHON_INSTANCE
        self.package = engine.DEPOT_PYTHON_PACKAGE
        self.marker = self.builder.depot / 'python3_bin_reldir.txt'
        self.client = b'owned CIPD test bytes'
        pin_inputs = {name: f'owned fixture for {name}'.encode()
                      for name in engine.DEPOT_BOOTSTRAP_INPUTS}
        for name, data in pin_inputs.items():
            path = self.builder.depot / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        self.pins = patch.multiple(engine, DEPOT_BOOTSTRAP_INPUTS={
            name: hashlib.sha256(data).hexdigest() for name, data in pin_inputs.items()
        }, DEPOT_CIPD_ARM_SHA256=hashlib.sha256(self.client).hexdigest())
        self.pins.start()
        self.addCleanup(self.pins.stop)
        self.builder.quick = self.inspect
        self.builder.run = self.provision
        self.issued = []
        self.checkouts = []
        self.observed = self.expected
        self.external_interpreter = None

    def inspect(self, *args, **kwargs):
        if args[-1] == 'HEAD':
            self.checkouts.append(args[-1])
            return engine.DEPOT_COMMIT
        if args[-1] == 'HEAD^{tree}':
            return engine.DEPOT_TREE
        if args[-1] == '--untracked-files=no':
            return ''
        if Path(args[0]) == self.builder.depot / 'python-bin/python3':
            self.assertEqual(self.marker.read_text(), self.relative.as_posix())
            return json.dumps({'architecture': 'arm64', 'version': [3, 11, 8],
                               'executable': str(self.builder.depot / self.relative / 'python3')})
        raise AssertionError(f'Unexpected tool: {args}')

    def provision(self, name, args, **kwargs):
        self.issued.append(name)
        self.assertFalse(self.marker.exists())
        self.assertEqual(kwargs['cwd'], self.builder.depot)
        self.assertTrue(kwargs['locked'])
        self.assertEqual(args[0], self.builder.depot / 'cipd')
        if name == '01-bootstrap-depot-python':
            self.assertEqual(args[1:6], ('ensure', '-log-level', 'warning', '-ensure-file', 'bootstrap/manifest.txt'))
            self.assertEqual(args[6:], ('-root', self.builder.depot / engine.DEPOT_PYTHON_BOOTSTRAP))
            interpreter = self.builder.depot / self.relative / 'python3'
            interpreter.parent.mkdir(parents=True)
            if self.external_interpreter:
                interpreter.symlink_to(self.external_interpreter)
            else:
                interpreter.write_bytes(b'owned Python fixture')
                interpreter.chmod(0o700)
            (self.builder.depot / '.cipd_client').write_bytes(self.client)
        elif name == '01-query-depot-python-pin':
            self.assertEqual(args[1:4], ('installed', '-root', self.builder.depot / engine.DEPOT_PYTHON_BOOTSTRAP))
            Path(args[-1]).write_text(json.dumps({'result': {'python3': [
                {'package': self.package, 'pin': {'package': self.package, 'instance_id': self.observed}},
            ]}}))
        else:
            raise AssertionError(f'Unexpected stage: {name}')

    def test_expected_cipd_instance_creates_exact_marker_then_probes_launcher(self):
        self.builder.bootstrap_depot_python()
        self.assertEqual(self.marker.read_text(), self.relative.as_posix())
        self.assertEqual(self.issued, ['01-bootstrap-depot-python', '01-query-depot-python-pin'])
        self.assertEqual(self.checkouts, ['HEAD', 'HEAD'])
        proof = self.builder.record['depotPython']
        self.assertEqual(proof['expectedPackage']['instance_id'], self.expected)
        self.assertEqual(proof['observedPackage']['pin']['instance_id'], self.expected)
        self.assertEqual(proof['launcher']['version'], [3, 11, 8])

    def test_wrong_installed_instance_refuses_before_marker(self):
        self.observed = 'unapproved'
        with self.assertRaisesRegex(engine.BuildError, 'installed Python package'):
            self.builder.bootstrap_depot_python()
        self.assertFalse(self.marker.exists())

    def test_changed_manifest_refuses_before_cipd(self):
        (self.builder.depot / 'bootstrap/manifest.txt').write_bytes(b'tampered revision')
        with self.assertRaisesRegex(engine.BuildError, 'Python input differs'):
            self.builder.bootstrap_depot_python()
        self.assertEqual(self.issued, [])
        self.assertFalse(self.marker.exists())

    def test_an_external_interpreter_symlink_never_becomes_the_launcher(self):
        self.external_interpreter = self.builder.root / 'outside-depot-python'
        self.external_interpreter.write_bytes(b'owned external test target')
        self.external_interpreter.chmod(0o700)
        with self.assertRaisesRegex(engine.BuildError, 'outside its owned CIPD directory'):
            self.builder.bootstrap_depot_python()
        self.assertFalse(self.marker.exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
