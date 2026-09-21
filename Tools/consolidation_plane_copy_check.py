#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded exact plane copy; preserve the exact planar-brush predecessor."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '946899c9106545183c7494f56ff1a6af66574ffe'
SOURCE = 'Sources/VoxeliaImaging/BinaryMaskPlaneCopy.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/BinaryMaskPlaneCopyTests.swift'
RECORD = 'Governance/CONSOLIDATION_PLANE_COPY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
CLIENT = 'Tests/Probes/PlaneCopy/Sources/PlaneCopyProbe/main.swift'
MANIFEST = 'Tests/Probes/PlaneCopy/Package.swift'
BOUND = {SOURCE, TEST, CLIENT, MANIFEST}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_plane_copy_check.py', 'Tools/Tests/test_consolidation_plane_copy_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive plane copy inventory']


def record_errors(record):
    expected = dict(additiveAPI=True, originalGeometryPreserved=True, orderedAssignments=True,
                    productPolicyIncluded=False, shaderArtifactsUnchanged=True, qualificationClaim=False,
                    immutableInput=True, externalPublicClient=True)
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(type(record.get(key)) is type(value) and record[key] == value
                         for key, value in expected.items())
    return [] if valid else ['plane copy contract claims differ']


def editing_errors(source):
    errors = source_errors({SOURCE: source})
    required = [
        'maximumPlanes >= 0, maximumVoxelAssignments >= 0',
        'copy.destinationIndices.count <= maximumPlanes',
        '(0..<shape.depth).contains(copy.sourceIndex)',
        '(0..<shape.depth).contains(index)',
        'shape.width.multipliedReportingOverflow(by: shape.height)',
        'plane.partialValue.multipliedReportingOverflow(by: copy.destinationIndices.count)',
        '!plane.overflow, !assignments.overflow',
        'assignments.partialValue <= maximumVoxelAssignments',
        'storage.count <= budget.maximumBytes',
        'try Task.checkCancellation()', 'guard !copy.destinationIndices.isEmpty else { return self }',
        'case .component: throw BinaryMaskPlaneCopyError.invalidAxis',
        'encoder.append(fieldIdentity)', 'encoder.append(copy.axis.rawValue)',
        'encoder.append(UInt64(copy.sourceIndex))', 'encoder.append(UInt64(index))',
        'let included = try storage.byte(at: source / 8)',
        'if included { bytes[target / 8] |= bit } else { bytes[target / 8] &= ~bit }',
        'geometry: geometry', 'canonicalPayload: encoder.finalize().bytes'
    ]
    code = compact(source)
    errors += ['missing plane-copy contract: ' + token for token in required if compact(token) not in code]
    anchors = ['copy.destinationIndices.count<=maximumPlanes',
               'assignments.partialValue<=maximumVoxelAssignments',
               '(0..<shape.depth).contains(index)', 'storage.count<=budget.maximumBytes',
               'varbytes=[UInt8]', 'fordestinationincopy.destinationIndices']
    positions = [code.find(token) for token in anchors]
    if -1 in positions or positions != sorted(positions):
        errors.append('plane-copy admission must precede allocation and output')
    return errors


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
            or ledger['items'][-1].get('id') != 'C47-bounded-mask-plane-copy'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace(
            'consolidation_planar_brush_check', 'consolidation_plane_copy_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        client = command(root, 'swift', 'run', '--package-path', 'Tests/Probes/PlaneCopy',
                         '--scratch-path', '.build/plane-copy-client', '-c', 'release',
                         '-Xswiftc', '-warnings-as-errors')
        print(client.stdout, flush=True)
        if client.returncode:
            print(client.stderr, flush=True)
            errors.append('external optimized plane-copy client failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-plane-copy-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            # Historic checkers recursively clone predecessors. Materialize this
            # boundary's objects so their unchanged shared clones do not exceed
            # Git's alternate-object-store nesting ceiling.
            if command(root, 'git', 'clone', '--quiet', '--shared', '--dissociate',
                       '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, flush=True)
                    print(result.stderr, flush=True)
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
    print(json.dumps({'gate': 'core-plane-copy', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
