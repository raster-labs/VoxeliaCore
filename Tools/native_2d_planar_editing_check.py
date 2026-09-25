#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Planar editing boundary, source seals and immutable predecessor replay."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'de85468e1436d4521af70b1b4916bb239fe05bb4'
RECORD = 'Governance/NATIVE_2D_PLANAR_EDITING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EDIT = 'Sources/VoxeliaImaging/PlanarBinaryMask.swift'
PATH = 'Sources/VoxeliaSpatial/PlanarPathDeformation.swift'
REGION = 'Sources/VoxeliaImaging/PlanarSampleRegion.swift'
BOUND = {EDIT, PATH, REGION, 'Tests/VoxeliaCoreFoundationTests/NativePlanarEditingTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/native_2d_planar_editing_check.py', 'Tools/Tests/test_native_2d_planar_editing_check.py'}
REQUIRED = {
    EDIT: ['private let mask: BinaryVoxelMask', 'z: 1', 'halfDepth: 0', 'PlanarVoxelBrushStroke(',
        'stroke.assignments(in:', 'mask.applying(edits,', 'maximumEdits.multipliedReportingOverflow',
        'scratch <= maximumScratchBytes', 'voxelCount <= maximumPixelCount',
        'result.count < maximumRunCount', 'try Task.checkCancellation()'],
    PATH: ['points.count <= maximumPointCount', 'translation == .zero', 'added <= maximumPointCount - count',
        'result.reserveCapacity(count)', 'perpendicular >= radius', 'divisionCount < Double(Int.max)',
        'firstIntersection.isFinite, lastIntersection.isFinite', 'fraction * fraction * (3 - 2 * fraction)',
        'try Task.checkCancellation()'],
    REGION: ['case mask(PlanarBinaryMask)', 'Double(mask.selectedPixelCount)', 'return try mask.contains(point)']
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside planar-editing inventory']


def contract_errors(sources):
    errors = source_errors(sources)
    for path, tokens in REQUIRED.items():
        errors += ['missing planar editing invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    valid = valid and record.get('reusesMaskKernels') is True and record.get('preservesPathVertices') is True
    valid = valid and record.get('domainMeaning') is False and record.get('productAdopted') is False
    valid = valid and record.get('qualificationClaim') is False
    return [] if valid else ['planar-editing claims differ']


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
    if (ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C52-planar-editing'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('native_2d_continuous_viewport_check',
            'native_2d_planar_editing_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-continuous-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-planar-editing', 'errors': errors}))
    sys.exit(bool(errors))
