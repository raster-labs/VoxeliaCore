#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exact byte-edit successor boundary, source seals and immutable predecessor replay."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '0b01337ed862810216f34de42572b24577314532'
RECORD = 'Governance/CONSOLIDATION_SCALAR_BYTE_EDIT.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EDIT = 'Sources/VoxeliaImaging/ScalarByteEditing.swift'
COPY = 'Sources/VoxeliaImaging/ScalarBytePlaneCopy.swift'
BOUND = {EDIT, COPY, 'Tests/VoxeliaCoreFoundationTests/ScalarByteEditingTests.swift',
         'Tests/VoxeliaCoreFoundationTests/ScalarBytePlaneCopyTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_scalar_byte_edit_check.py', 'Tools/Tests/test_consolidation_scalar_byte_edit_check.py'}
REQUIRED = {
    EDIT: ['try Task.checkCancellation()', 'maximumEdits >= 0', 'edits.count <= maximumEdits',
        'layout.encoding == .unsignedInteger8', 'layout.components == [.scalar]',
        'significantBits == .fullWidth(for: .unsignedInteger8)', 'guard !edits.isEmpty else { return self }',
        'storage.count <= budget.maximumBytes', 'voxel.x >= 0, voxel.x < size.x',
        'voxel.y >= 0, voxel.y < size.y', 'voxel.z >= 0, voxel.z < size.z',
        'encoder.append(sourceIdentity.digest)', 'encoder.append(contentIdentity)',
        'bytes[index] = try storage.byte(at: index)', 'component: 0)] = edit.value',
        'layout: layout, byteOrder: byteOrder, significantBits: significantBits',
        'calibration: calibration, polarity: polarity, geometry: geometry',
        'storedValueExclusion: storedValueExclusion'],
    COPY: ['try Task.checkCancellation()', 'try requireEditableBytes()',
        'maximumPlanes >= 0, maximumVoxelAssignments >= 0',
        'copy.destinationIndices.count <= maximumPlanes', '(0..<depth).contains(copy.sourceIndex)',
        'width.multipliedReportingOverflow(by: height)',
        'plane.partialValue.multipliedReportingOverflow(by: copy.destinationIndices.count)',
        '!plane.overflow, !work.overflow, work.partialValue <= maximumVoxelAssignments',
        '(0..<depth).contains(destination)', 'guard !copy.destinationIndices.isEmpty else { return self }',
        'storage.count <= budget.maximumBytes', 'bytes[target] = try storage.byte(at: source)',
        'encoder.append(sourceIdentity.digest); encoder.append(contentIdentity)',
        'return try editedBytes(bytes, budget: budget, operation: encoder.finalize())']
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside scalar-byte inventory']


def contract_errors(sources):
    errors = source_errors(sources)
    for path, tokens in REQUIRED.items():
        errors += ['missing byte invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    valid = valid and record.get('exactStoredBytes') is True and record.get('immutableSourceReads') is True
    valid = valid and record.get('domainMeaning') is False and record.get('productAdopted') is False
    valid = valid and record.get('qualificationClaim') is False
    return [] if valid else ['scalar-byte claims differ']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        return errors + ['required regular file missing']
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += contract_errors({p: (root / p).read_text() for p in REQUIRED})
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C50-scalar-byte-editing'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_mixed_overlay_check',
            'consolidation_scalar_byte_edit_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-byte-edit-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            for args in [('clone', '--quiet', '--shared', '--dissociate', '--no-checkout', str(root), str(clone)),
                         ('-C', str(clone), 'checkout', '--quiet', '--detach', BASE)]:
                if command(root, 'git', *args).returncode:
                    return errors + ['reference clone/checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr, flush=True)
                    errors.append('reference failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-scalar-byte-edit', 'errors': errors}))
    sys.exit(bool(errors))
