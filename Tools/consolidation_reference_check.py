#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded geometric framing successor with byte-preserved predecessor replay."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
ROOT = Path(__file__).resolve().parents[1]
ENTRY = '8bd2c9b7dcaac5d8f73902d5219b15a4b66e650e'
PROJECTION = 'Sources/VoxeliaImaging/VoxelGridProjection.swift'
STACK = 'Sources/VoxeliaImaging/ScalarVolumePlaneStack.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ScalarVolumePlaneStackTests.swift'
RECORD = 'Governance/CONSOLIDATION_REFERENCE_PLANES.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
NEW = {PROJECTION, STACK, TEST, RECORD, 'Tools/consolidation_reference_check.py',
       'Tools/Tests/test_consolidation_reference_check.py'}
ALLOWED = NEW | {LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh'}


def run(root, *args):
    return subprocess.run(args, cwd=root, capture_output=True, text=True, timeout=600)


def source_errors(projection, stack):
    errors = []
    for path, source in [(PROJECTION, projection), (STACK, stack)]:
        code = re.sub(r'(?m)//[^\n]*', '', source)
        if set(re.findall(r'(?m)^\s*import\s+(\w+)', code)) != {'VoxeliaCore', 'VoxeliaSpatial'}:
            errors.append('geometric dependency boundary differs: ' + path)
        for token in ['DICOM', 'Medical', 'Hounsfield', 'Patient', 'Anatomical', 'OneRender', 'CGImage',
                      'Metal', 'Task', 'Unsafe', 'NativeScalarVolume', 'storedInteger(', 'execute(',
                      'extension ', 'fatalError(', 'preconditionFailure(', 'try!']:
            if token in code: errors.append('non-geometric responsibility: ' + token)
        if not source.startswith('// SPDX-License-Identifier: MIT\n') or '#if !arch(arm64)' not in source:
            errors.append('source license/platform guard missing: ' + path)
    required = {
        PROJECTION: ['public struct VoxelGridProjectedBounds', 'public struct VoxelGridProjection',
                     'worldToProjected = try projectedToWorld.inverted()',
                     'frame.origin.displacement(to: geometry.frame.origin)',
                     'counts.map { $0 - 1 }', 'halfExtent(counts: counts, steps: steps)',
                     'Double(exactly: count)', 'value - (value - 0.5) == 0.5',
                     'half == 0 ? span == 0 : span > 0', 'voxelSupport.extent.z > 0',
                     'geometry.indexToWorld.rowMajor + projectedToWorld.rowMajor'],
        STACK: ['public struct ScalarVolumePlaneStack', 'VoxelGridProjection(geometry: geometry, onto: frame)',
                'projection.voxelSupport', 'projection.sampleCenters.extent.z',
                'projection.sampleCenters.minimum.z', 'includingEndpoints: false', 'includingEndpoints: true',
                'maximumCount: maximumCounts.x', 'maximumCount: maximumCounts.y', 'maximumCount: maximumCounts.z',
                'count <= maximumCount', 'span / Double(intervals) > maximumSpacing',
                'addingReportingOverflow', 'Double(exactly: count)', 'exact - (exact - 0.5) == 0.5',
                'depth.offset(at: index)', '_ = try grid(at: planeCount - 1)',
                'encoder.append(projection.contentIdentity)', 'encoder.append(firstGrid.contentIdentity)',
                'encoder.append(depth.contentIdentity)', 'maximumSpacing.x, maximumSpacing.y, maximumSpacing.z',
                'maximumCounts.x, maximumCounts.y, maximumCounts.z']}
    for path, source in [(PROJECTION, projection), (STACK, stack)]:
        code = re.sub(r'(?m)//[^\n]*', '', source)
        for token in required[path]:
            if token not in code: errors.append('required geometry/admission/identity missing: ' + token)
    return errors


def ledger_errors(before, after):
    before, after = dict(before), dict(after)
    old = before.pop('items')
    new = after.pop('items', [])
    if before != after or new[:len(old)] != old or len(new) != len(old) + 1:
        return ['conceptual reuse history changed beyond one appended item']
    if new[-1].get('id') != 'C07-C14-reference-planes' or new[-1].get('sourceCommit') != 'fbb1b932bf6bc8e576904cd5a3dfd5e31732165a':
        return ['reference-plane conceptual source differs']
    return []


def record_errors(record):
    if record.get('entryCoreRevision') != ENTRY or any(record.get(key) is not False for key in [
            'sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']):
        return ['reference-plane successor scope differs']
    return []


def inventory_errors(changed, untracked):
    errors = []
    for line in changed.splitlines():
        parts = line.split('\t')
        if len(parts) != 2 or parts[0] not in {'A', 'M'} or parts[1] not in ALLOWED:
            errors.append('historical source, test or authority changed')
    if set(untracked.splitlines()) - NEW:
        errors.append('unadmitted successor file')
    return errors


def entrypoint_errors(before_lint, lint, before_conformance, conformance):
    expected_lint = before_lint.replace('Tools/consolidation_check.py', 'Tools/consolidation_reference_check.py')
    expected = before_conformance.replace('Tools/consolidation_check.py', 'Tools/consolidation_reference_check.py')
    first = expected.index('# The immutable initial Metal-plane checker')
    last = expected.index('    python3 -m unittest discover', first)
    expected = (expected[:first] + '# Existing checker suites run in the exact predecessor clone above.\n'
                + 'for test_pattern in test_consolidation_reference_check.py; do\n' + expected[last:])
    return [] if lint == expected_lint and conformance == expected else ['verification entrypoint changed beyond routing']


def evaluate(root, replay=False):
    def git(*args):
        result = run(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    if run(root, 'git', 'merge-base', '--is-ancestor', ENTRY, 'HEAD').returncode:
        return ['exact predecessor is not retained']
    errors = inventory_errors(git('diff', '--name-status', ENTRY, '--'),
                              git('ls-files', '--others', '--exclude-standard'))
    if any(not (root / path).is_file() for path in ALLOWED): errors.append('required successor file missing')
    expected_sources = set(git('ls-tree', '-r', '--name-only', ENTRY, 'Sources').splitlines()) | {PROJECTION, STACK}
    actual_sources = {str(p.relative_to(root)) for p in (root / 'Sources').rglob('*') if p.is_file()}
    if actual_sources != expected_sources: errors.append('actual source/resource inventory differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', ENTRY + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    errors.extend(entrypoint_errors(git('show', ENTRY + ':Scripts/lint.sh'), (root / 'Scripts/lint.sh').read_text(),
                  git('show', ENTRY + ':Scripts/conformance.sh'), (root / 'Scripts/conformance.sh').read_text()))
    errors.extend(ledger_errors(json.loads(git('show', ENTRY + ':' + LEDGER)),
                                json.loads((root / LEDGER).read_text())))
    errors.extend(record_errors(json.loads((root / RECORD).read_text())))
    errors.extend(source_errors((root / PROJECTION).read_text(), (root / STACK).read_text()))
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-reference-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if run(root, 'git', 'clone', '--quiet', '--no-local', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['predecessor clone failed']
            if run(clone, 'git', 'checkout', '--quiet', '--detach', ENTRY).returncode:
                return errors + ['predecessor checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = run(clone, 'bash', script)
                print(json.dumps({'predecessor': ENTRY, 'command': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr)
                    errors.append('exact predecessor gate failed: ' + script)
    return errors


def main():
    if sys.argv[1:] not in (['lint'], ['conformance']): return 2
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        print(json.dumps({'status': 'fail', 'reason': type(error).__name__})); return 2
    print(json.dumps({'gate': 'core-reference-planes', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    return int(bool(errors))


if __name__ == '__main__': raise SystemExit(main())
