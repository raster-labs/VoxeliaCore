#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded membership editing; preserve the exact camera successor as predecessor."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'ec36da489b5b580cb7797fe521942cc2ca907612'
SOURCE = 'Sources/VoxeliaImaging/BinaryMaskMembershipEditing.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/BinaryMaskMembershipEditingTests.swift'
RECORD = 'Governance/CONSOLIDATION_MASK_EDITING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
BOUND = {SOURCE, TEST}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_mask_editing_check.py', 'Tools/Tests/test_consolidation_mask_editing_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive mask editing inventory']


def record_errors(record):
    expected = dict(additiveAPI=True, originalGeometryPreserved=True, orderedAssignments=True,
                    productPolicyIncluded=False, shaderArtifactsUnchanged=True, qualificationClaim=False)
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(type(record.get(key)) is type(value) and record[key] == value
                         for key, value in expected.items())
    return [] if valid else ['mask editing contract claims differ']


def editing_errors(source):
    code = compact(source)
    required = ['guard maximumEdits >= 0', 'guard edits.count <= maximumEdits',
        'guard !edits.isEmpty else { return self }', 'guard storage.count <= budget.maximumBytes',
        'let operation = try membershipEditIdentity(edits)', 'encoder.append(fieldIdentity)',
        'encoder.append(UInt64(edits.count))', 'voxel.x >= 0, voxel.x < size.x',
        'voxel.y >= 0, voxel.y < size.y', 'voxel.z >= 0, voxel.z < size.z',
        'encoder.append(UInt64(voxel.x))', 'encoder.append(UInt64(voxel.y))',
        'encoder.append(UInt64(voxel.z))', 'encoder.append(edit.included)',
        'var bytes = [UInt8](repeating: 0, count: storage.count)',
        'bytes[index] = try storage.byte(at: index)', '(voxel.z * size.y + voxel.y) * size.x + voxel.x',
        'let bit = UInt8(1) << (flat % 8)',
        'if edit.included { bytes[flat / 8] |= bit } else { bytes[flat / 8] &= ~bit }',
        'ImmutableByteStorage(adopting: bytes, budget: budget)', 'geometry: geometry',
        'canonicalPayload: operation.bytes']
    errors = ['mask edit contract missing: ' + token for token in required if compact(token) not in code]
    if code.count('ifindex.isMultiple(of:4096){tryTask.checkCancellation()}') != 3:
        errors.append('bounded cancellation checkpoints differ')
    if code.count('tryTask.checkCancellation()') != 6:
        errors.append('admission/publication cancellation differs')
    anchors = ['tryTask.checkCancellation()', 'guardmaximumEdits>=0', 'guardedits.count<=maximumEdits',
               'guard!edits.isEmpty', 'guardstorage.count<=budget.maximumBytes',
               'letoperation=trymembershipEditIdentity(edits)', 'varbytes=[UInt8]']
    positions = [code.find(token) for token in anchors]
    if -1 in positions or positions != sorted(positions):
        errors.append('admission must precede allocation')
    return errors + source_errors({SOURCE: source})


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git reference unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
                              + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / path).is_file() or (root / path).is_symlink() for path in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += editing_errors((root / SOURCE).read_text())
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items']
            or ledger['items'][-1].get('id') != 'C45-bounded-mask-membership-editing'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace(
            'consolidation_camera_tumble_check', 'consolidation_mask_editing_check')
        if path == 'Scripts/conformance.sh':
            expected = expected.replace(' test_camera_tumble_toolchain_driver.py;', ';')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-mask-edit-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--shared', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-mask-editing', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
