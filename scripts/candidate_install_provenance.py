"""Authenticate the one current-source diagnostic installer build."""
import hashlib
import io
import json
from pathlib import PurePosixPath
import re
import stat
import zipfile

SOURCE = '6479800abd4741f4175cde2dff5f5b1166a3494e'
WORKFLOW = 'b6aad178370fa0f43db79202520010fd2bfb4435'
RUN = 46807937505
BRANCH = 'diagnostic/package-source-025'
REPOSITORY_ID = 1449823948
REPOSITORY = 'SinfulSoul007/alcove'
PACKAGE_NAME = 'Alcove-diagnostic-candidate-025-46807937505-1'
RECEIPT_NAME = 'candidate-source-receipt-46807937505-1'
MAX_RECEIPT = 2 * 1024 ** 2
MAX_PACKAGE = 128 * 1024 ** 2


def require(condition, message):
    if not condition:
        raise ValueError(message)


def owned_repository(repository):
    return (isinstance(repository, dict) and repository.get('id') == REPOSITORY_ID
            and isinstance(repository.get('full_name'), str)
            and repository['full_name'].lower() == REPOSITORY.lower())


def select_artifacts(run, artifacts):
    require(isinstance(run, dict), 'Missing qualification run')
    require(run.get('id') == RUN and type(run.get('run_attempt')) is int
            and run['run_attempt'] == 1 and run.get('head_sha') == WORKFLOW
            and run.get('head_branch') == BRANCH and run.get('event') == 'push'
            and run.get('path') == '.github/workflows/ci.yml'
            and run.get('status') == 'completed' and run.get('conclusion') == 'success'
            and owned_repository(run.get('repository'))
            and owned_repository(run.get('head_repository')), 'Unqualified diagnostic build')
    require(isinstance(artifacts, list) and len(artifacts) == 2, 'Expected two unique build artifacts')
    selected = {}
    identities = set()
    for artifact in artifacts:
        require(isinstance(artifact, dict), 'Invalid artifact metadata')
        name = artifact.get('name')
        require(isinstance(name, str) and name in (PACKAGE_NAME, RECEIPT_NAME)
                and name not in selected, 'Unexpected or duplicated artifact')
        identity = artifact.get('id')
        require(type(identity) is int and identity > 0 and identity not in identities,
                'Invalid or repeated artifact identifier')
        size = artifact.get('size_in_bytes')
        limit = MAX_PACKAGE if name == PACKAGE_NAME else MAX_RECEIPT
        require(type(size) is int and 0 < size <= limit and artifact.get('expired') is False,
                'Expired or unbounded artifact')
        require(isinstance(artifact.get('digest'), str)
                and re.fullmatch(r'sha256:[a-f0-9]{64}', artifact['digest']) is not None,
                'Missing artifact digest')
        origin = artifact.get('workflow_run')
        require(isinstance(origin, dict) and origin.get('id') == RUN
                and origin.get('head_sha') == WORKFLOW and origin.get('head_branch') == BRANCH
                and origin.get('repository_id') == REPOSITORY_ID
                and origin.get('head_repository_id') == REPOSITORY_ID, 'Foreign artifact origin')
        selected[name] = artifact
        identities.add(identity)
    return selected[PACKAGE_NAME], selected[RECEIPT_NAME]


def read_receipt(blob, metadata):
    require(isinstance(blob, bytes) and 0 < len(blob) <= MAX_RECEIPT,
            'Unbounded receipt archive')
    require(isinstance(metadata, dict) and type(metadata.get('size_in_bytes')) is int
            and len(blob) == metadata['size_in_bytes']
            and metadata.get('digest') == 'sha256:' + hashlib.sha256(blob).hexdigest(),
            'Receipt archive differs from its GitHub digest or length')
    try:
        with zipfile.ZipFile(io.BytesIO(blob)) as archive:
            entries = archive.infolist()
            require(len(entries) == 1, 'Receipt archive contains extra members')
            entry = entries[0]
            require(entry.filename == 'input-receipt.json'
                    and stat.S_IFMT(entry.external_attr >> 16) in (0, stat.S_IFREG)
                    and 0 < entry.file_size <= MAX_RECEIPT
                    and not (entry.flag_bits & 1)
                    and entry.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED),
                    'Unexpected receipt member, file type or size')
            with archive.open(entry) as incoming:
                payload = incoming.read(MAX_RECEIPT + 1)
            require(len(payload) == entry.file_size, 'Truncated or oversized receipt payload')
            record = json.loads(payload)
    except (zipfile.BadZipFile, UnicodeError) as error:
        raise ValueError('Invalid receipt archive') from error
    require(isinstance(record, dict), 'Receipt must be an object')
    return record


def validate_inputs(receipt, expected):
    require(isinstance(expected, dict) and bool(expected), 'Missing exact Git source inputs')
    for name, digest in expected.items():
        require(isinstance(name, str) and not PurePosixPath(name).is_absolute()
                and '..' not in PurePosixPath(name).parts and isinstance(digest, str)
                and re.fullmatch(r'[a-f0-9]{64}', digest) is not None, 'Invalid expected Git input')
    require(isinstance(receipt, dict) and receipt.get('source') == SOURCE
            and receipt.get('inputsUnchanged') is True and receipt.get('checkoutUnchanged') is True
            and receipt.get('inputs') == expected, 'Build source or tracked inputs do not match')
    return SOURCE
