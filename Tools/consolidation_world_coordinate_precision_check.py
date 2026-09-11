#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reuse local world-coordinate projection for sampling; preserve predecessor verification."""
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
BASE = '457b04e25e48a3ff60e0b126c59e1d517d4ebb01'
RECORD = 'Governance/CONSOLIDATION_WORLD_COORDINATE_PRECISION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift'}
BOUND = {'Tests/VoxeliaCoreFoundationTests/ScalarWorldCoordinatePrecisionTests.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Tests/VoxeliaCoreFoundationTests/MetalWorldCoordinatePrecisionTests.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_world_coordinate_precision_check.py", "Tools/Tests/test_consolidation_world_coordinate_precision_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside world-coordinate-precision inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['reusesVoxelCoordinateProjection', 'originSubtractionBeforeBasis', 'spacingDivisionAfterBasis', 'sharedNearestSelection', 'closedHalfVoxelSupport', 'preservesSourceSamples', 'preservesCoverage', 'boundedGeometryParameters', 'sameMetalTablesAllocation', 'preservesMaskCoordinates', 'shaderArtifactsUnchanged', 'conservativeStructuralDependencies'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim', 'exactGeometricTruthClaim', 'performanceQualification', 'independentDICOMGeometryGateClosed', 'epsilonSnappingAdded'])
    return [] if valid else ['world-coordinate-precision ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'MetalPlaneNearestCoordinates.swift': ['Self.inverseMayDepend(basis,indexAxis:axis,worldAxis:$0)&&components[$0]!=0', 'letrows=(0..<3).filter{$0!=worldAxis}', 'letcolumns=(0..<3).filter{$0!=indexAxis}', '(basis[rows[0]][columns[0]]!=0&&basis[rows[1]][columns[1]]!=0)||(basis[rows[0]][columns[1]]!=0&&basis[rows[1]][columns[0]]!=0)', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'sampler.nearestVoxelIndices(at:sampler.voxelIndex(ofWorldPoint:point))', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)'], 'ScalarVolumeSampler.swift': ['privateletcoordinates:VoxelCoordinateProjection', 'coordinates=tryVoxelCoordinateProjection(geometry:volume.geometry)', 'letindex=trycoordinates.indexPosition(of:point)', 'x:Self.bracket(index.x,count:dimensions.x)?.nearest', 'y:Self.bracket(index.y,count:dimensions.y)?.nearest', 'z:Self.bracket(index.z,count:dimensions.z)?.nearest']}
    errors = []
    for name, tokens in required.items():
        errors += [name + ': missing invariant ' + token for token in tokens if token not in source[name]]
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender',
                      'fatalError(', '[Double](repeating:', 'MTLCreateSystemDefaultDevice(']:
            if token in value: errors.append(name + ': prohibited domain, backend or sample staging')
    for name, value in sources.items():
        # Negated optional mask membership uses `try !predicate`, not forced try.
        code = re.sub(r'/\*.*?\*/|//[^\n]*', '', value, flags=re.S)
        if re.search(r'\btry!(?=\s|[A-Za-z_(])', code): errors.append(name + ': forced try')
    return errors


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
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-world-coordinate-precision':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_nearest_geometry_check', 'consolidation_world_coordinate_precision_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    # The common projection, all shader artifacts, linear/volume device math,
    # address packet layout and resource admission are byte-identical to BASE.
    # Inventory enforcement above includes untracked files and historical tests.
    path = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
    previous_sampler = git('show', BASE + ':' + path)
    expected = previous_sampler.replace(
        'private let worldToIndex: AffineTransform3D',
        'private let coordinates: VoxelCoordinateProjection').replace(
        'worldToIndex = try volume.geometry.indexToWorld.inverted()',
        'coordinates = try VoxelCoordinateProjection(geometry: volume.geometry)').replace(
        'let index = try worldToIndex.transform(point)',
        'let index = try coordinates.indexPosition(of: point)')
    if (root / path).read_text() != expected:
        errors.append('sampler changed outside shared coordinate projection reuse')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_world_coordinate_precision_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('world-coordinate-precision checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-world-coordinate-precision-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-world-coordinate-precision', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
