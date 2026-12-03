from pathlib import Path
from reference_provenance import observed_hash

def observe_original(stage,expected,archive,archive_hash):
    stage=Path(stage)
    members={name:observed_hash(stage/name) for name in expected}
    actual={p.relative_to(stage).as_posix() for p in stage.rglob('*') if p.is_file()}
    after=observed_hash(archive)
    return dict(unchanged=members==expected and actual==set(expected) and after==archive_hash,archiveAfterSHA256=after)
