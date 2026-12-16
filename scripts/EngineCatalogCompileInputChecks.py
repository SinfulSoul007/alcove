"""Exercise actual generated-include input freezing without launching an engine."""
import importlib.util
from pathlib import Path
import shutil
import tempfile

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('catalog_compiler_verifier', root/'scripts/verify-chromium-page-backend.py')
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)
with tempfile.TemporaryDirectory(prefix='alcove-compiler-inputs-') as temporary:
    include = Path(temporary)
    header = include/'ArdiaCore.h'
    module = include/'module.modulemap'
    shutil.copyfile(root/'.build/chromium-page-inputs/ArdiaCore.h', header)
    module.write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    before = verifier.freeze_compiler_inputs([], include)
    assert str(header.absolute()) in before and str(module.absolute()) in before
    assert verifier.compiler_inputs_unchanged(before)
    original = header.read_bytes()
    header.write_bytes(original+b'\n')
    assert not verifier.compiler_inputs_unchanged(before)
    header.write_bytes(original)
    module.write_text(module.read_text()+'\n')
    assert not verifier.compiler_inputs_unchanged(before)
    header.write_bytes(original+b'\n')
    try:
        verifier.freeze_compiler_inputs([], include)
    except AssertionError:
        pass
    else:
        raise AssertionError('An unauthenticated imported header was frozen as trusted')
with tempfile.TemporaryDirectory(prefix='alcove-compiler-alias-') as temporary:
    include = Path(temporary)
    canonical = include/'canonical.h'
    changed = include/'changed.h'
    original = (root/'.build/chromium-page-inputs/ArdiaCore.h').read_bytes()
    canonical.write_bytes(original)
    changed.write_bytes(original+b'\n')
    alias = include/'ArdiaCore.h'
    alias.symlink_to(canonical.name)
    (include/'module.modulemap').write_text('module ArdiaCore [system] { header "ArdiaCore.h" export * }\n')
    before = verifier.freeze_compiler_inputs([], include)
    alias.unlink();alias.symlink_to(changed.name)
    assert not verifier.compiler_inputs_unchanged(before), 'Changed compiler alias target was invisible to the receipt'
print('Compiler include inputs: 5 checks, 0 failures')
