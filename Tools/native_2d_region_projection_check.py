#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Packed-region projection boundary, source seals and immutable predecessor replay."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'c4c9080d3ca014ccf16d2c771fe1db0cd9d71515'
RECORD = 'Governance/NATIVE_2D_REGION_PROJECTION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EDIT = 'Sources/VoxeliaImaging/PlanarRegionProjection.swift'
HISTORY = 'Sources/VoxeliaImaging/PlanarSampleRegion.swift'
BOUND = {EDIT, HISTORY, 'Tests/VoxeliaCoreFoundationTests/PlanarRegionProjectionTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/native_2d_region_projection_check.py', 'Tools/Tests/test_native_2d_region_projection_check.py'}
REQUIRED = {
    EDIT: ['try Task.checkCancellation()', 'maximumPointCount >= 4',
        'matrix[10] == 1, matrix[11] == 0', 'let inverse = try transform.inverted()',
        'if try origin.dot(origin) <= 1 { return true }',
        'let lengthSquared = try direction.dot(direction)',
        'if try vector.dot(vector) <= 1 { return true }',
        'viewport.viewportPosition(for: center)'],
    HISTORY: ['public func projected(in viewport: ScalarPlaneContinuousViewport,',
        'maximumPointCount >= polygon.vertices.count', 'points.reserveCapacity(polygon.vertices.count)',
        'points.append(try viewport.viewportPosition(for: point))',
        'throw PlanarRegionProjectionError.maskRequiresMembership']
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside region-projection inventory']


def history_errors(before, after):
    return [] if after.startswith(before) and after != before else ['historical region source rewritten']


def contract_errors(sources):
    errors = source_errors(sources)
    for path, tokens in REQUIRED.items():
        errors += ['missing region projection invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    valid = valid and record.get('preservesPrimitive') is True and record.get('analyticEllipse') is True
    valid = valid and record.get('domainMeaning') is False and record.get('productAdopted') is False
    valid = valid and record.get('qualificationClaim') is False
    return [] if valid else ['region-projection claims differ']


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
    errors += history_errors(git('show', BASE + ':' + HISTORY), (root / HISTORY).read_text())
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C55-region-projection'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('native_2d_rectangle_query_check',
            'native_2d_region_projection_check')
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
    print(json.dumps({'gate': 'core-region-projection', 'errors': errors}))
    sys.exit(bool(errors))
