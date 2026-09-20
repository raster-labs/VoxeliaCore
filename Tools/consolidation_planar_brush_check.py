#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded planar brush geometry; preserve the exact membership-editing predecessor."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '0ec2fa544543463ee4ebc618226090dfb3b9a631'
SOURCE = 'Sources/VoxeliaImaging/PlanarVoxelBrushStroke.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/PlanarVoxelBrushStrokeTests.swift'
RECORD = 'Governance/CONSOLIDATION_PLANAR_BRUSH.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
CANDIDATES = 'Sources/VoxeliaImaging/PlanarVoxelBrushCandidates.swift'
CLIENT = 'Tests/Probes/PlanarBrush/Sources/PlanarBrushProbe/main.swift'
MANIFEST = 'Tests/Probes/PlanarBrush/Package.swift'
BOUND = {SOURCE, CANDIDATES, TEST, CLIENT, MANIFEST}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_planar_brush_check.py', 'Tools/Tests/test_consolidation_planar_brush_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive mask editing inventory']


def record_errors(record):
    expected = dict(additiveAPI=True, originalGeometryPreserved=True, orderedAssignments=True,
                    productPolicyIncluded=False, shaderArtifactsUnchanged=True, qualificationClaim=False,
                    conservativeCandidates=True, externalPublicClient=True)
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(type(record.get(key)) is type(value) and record[key] == value
                         for key, value in expected.items())
    return [] if valid else ['mask editing contract claims differ']


def editing_errors(source, candidates):
    required = {
        SOURCE: ['points.count <= maximumPointCount', 'radius.isFinite, radius > 0',
            'halfDepth.isFinite, halfDepth >= 0', 'maximumTests >= 0, maximumEdits >= 0',
            'tests <= maximumTests', 'count.multipliedReportingOverflow',
            'guard result.count < maximumEdits', 'try Task.checkCancellation()',
            'try PlanarVoxelBrushCandidates(geometry: geometry, stroke: self).visit',
            'abs(depth) <= halfDepth', 'fraction = min(1, max(0,',
            'guard value.isFinite', 'included: included'],
        CANDIDATES: ['[2, 1, 0].first', 'try Task.checkCancellation()',
            'geometry.indexToWorld.rowMajor', 'try visit(lower: lower, upper: firstUpper, body)',
            'try visit(lower: secondLower, upper: upper, body)', 'lower.nextDown, upper.nextUp',
            'return Self(-.infinity, .infinity)', 'BrushInterval(0, 1) * (end - start)',
            'if index.isMultiple(of: 256)', 'projected(stroke.frame.zAxis).overlaps',
            'projected(stroke.frame.xAxis).overlaps(horizontal)',
            'projected(stroke.frame.yAxis).overlaps(vertical)']
    }
    sources = {SOURCE: source, CANDIDATES: candidates}
    errors = source_errors(sources)
    for path, tokens in required.items():
        code = compact(sources[path])
        errors += [path + ': missing brush contract: ' + token
                   for token in tokens if compact(token) not in code]
    code = compact(source)
    anchors = ['count.multipliedReportingOverflow', 'tests<=maximumTests',
               'varresult:[VoxelMembershipEdit]=[]', 'PlanarVoxelBrushCandidates(']
    positions = [code.find(token) for token in anchors]
    if -1 in positions or positions != sorted(positions):
        errors.append('brush work admission must precede traversal/output')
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
    errors += editing_errors((root / SOURCE).read_text(), (root / CANDIDATES).read_text())
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items']
            or ledger['items'][-1].get('id') != 'C46-planar-voxel-brush-stroke'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace(
            'consolidation_mask_editing_check', 'consolidation_planar_brush_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        client = command(root, 'swift', 'run', '--package-path', 'Tests/Probes/PlanarBrush',
                         '--scratch-path', '.build/planar-brush-client', '-c', 'release',
                         '-Xswiftc', '-warnings-as-errors')
        print(client.stdout, flush=True)
        if client.returncode:
            errors.append('external optimized brush client failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-brush-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-planar-brush', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
