#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Explicit generic transverse frame seed and shared projection; exact predecessor verification."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
sys.dont_write_bytecode = True
from consolidation_coordinates_check import command

ROOT = Path(__file__).resolve().parents[1]
BASE = '6f5325c28f11cc78a455bec026ba9df3064cb070'
RECORD = 'Governance/CONSOLIDATION_TRANSVERSE_FRAME.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaSpatial/TransverseFrame3D.swift', 'Sources/VoxeliaSpatial/PolylineFrameField3D.swift'}
BOUND = {'Tests/VoxeliaCoreFoundationTests/TransverseFrameTests.swift', 'Sources/VoxeliaSpatial/TransverseFrame3D.swift', 'Sources/VoxeliaSpatial/PolylineFrameField3D.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_transverse_frame_check.py", "Tools/Tests/test_consolidation_transverse_frame_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside transverse-frame inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['explicitReferenceDirection', 'sharedProjectionKernel', 'existingProjectionArithmeticRetained', 'parallelReferenceRefusalCorrected', 'checkedFiniteArithmetic', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'medicalApplicabilityEstablished', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['transverse-frame ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    errors = []
    # These are boundary guards, not a substitute for numerical runtime tests.
    for name, value in sources.items():
        if not value.startswith('// SPDX-License-Identifier: MIT') or '#if !arch(arm64)' not in value:
            errors.append('source license or platform guard missing: ' + name)
    imports = set(re.findall(r'^import (\w+)', '\n'.join(sources.values()), flags=re.M))
    if not imports <= {'Foundation', 'VoxeliaSpatial'}:
        errors.append('unexpected production import')
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender',
                      'fatalError(', '[Double](repeating:', 'MTLCreateSystemDefaultDevice(']:
            if token in value: errors.append(name + ': prohibited domain, backend or sample staging')
    for name, value in sources.items():
        # Negated optional mask membership uses `try !predicate`, not forced try.
        code = re.sub(r'/\*.*?\*/|//[^\n]*', '', value, flags=re.S)
        if re.search(r'\btry!(?=\s|[A-Za-z_(])', code): errors.append(name + ': forced try')
    return errors


def relocation_errors(before, after, helper):
    start = before.index('        let along = try vector.dot(tangent.vector)', before.index('private static func perpendicular'))
    end = before.index('\n    }', start)
    body = before[start:end]
    expected = before[:start] + '        try transverseUnitDirection(vector, to: tangent)' + before[end:]
    helper_start = helper.index('    let along = try vector.dot(tangent.vector)')
    prefix = compact(helper[helper.index('func transverseUnitDirection'):helper_start])
    if not prefix.endswith('guardtrytangent.vector.cross(vector).magnitude()>0else{throwSpatialPathRefusal.ambiguousTransport}'):
        return ['shared parallel reference refusal missing']
    helper_end = helper.index('\n}', helper_start)
    return [] if after == expected and compact(helper[helper_start:helper_end]) == compact(body) else ['shared projection relocation changed existing transport arithmetic']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += source_errors({Path(p).name: (root / p).read_text() for p in PRODUCTION if p.endswith(('.swift', '.metal'))})
    path = 'Sources/VoxeliaSpatial/PolylineFrameField3D.swift'
    errors += relocation_errors(git('show', BASE + ':' + path), (root/path).read_text(),
        (root/'Sources/VoxeliaSpatial/TransverseFrame3D.swift').read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C17-transverse-frame':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_raster_rendering_check', 'consolidation_transverse_frame_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_transverse_frame_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('transverse-frame checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-transverse-frame-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--no-local', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr)
                    errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']): sys.exit(2)
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)})); sys.exit(2)
    print(json.dumps({'gate': 'core-transverse-frame', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
