#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Certified world-boundary order for shared nearest selection; preserve predecessor verification."""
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
BASE = 'fa54aea7111d8ef01a4e6da9521175bea2f9d0b5'
RECORD = 'Governance/CONSOLIDATION_WORLD_NEAREST_BOUNDARY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaSpatial/OutwardInterval.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaSpatial/CartesianFrameCoordinateOrder.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaImaging/NearestWorldVoxelProjection.swift', 'Sources/VoxeliaSpatial/ExactBinary.swift'}
BOUND = {'Tools/plane_presentation_probe.py', 'Tools/generate_world_boundary_reference.py', 'Sources/VoxeliaImaging/NearestWorldVoxelProjection.swift', 'Tests/VoxeliaCoreFoundationTests/MetalWorldNearestBoundaryTests.swift', 'Tests/VoxeliaCoreFoundationTests/WorldBoundaryReferenceVectors.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Tests/VoxeliaCoreFoundationTests/ScalarWorldNearestBoundaryTests.swift', 'Sources/VoxeliaSpatial/OutwardInterval.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaSpatial/CartesianFrameCoordinateOrder.swift', 'Tests/VoxeliaCoreFoundationTests/ExactWorldBoundaryTests.swift', 'Sources/VoxeliaSpatial/ExactBinary.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_world_nearest_boundary_check.py", "Tools/Tests/test_consolidation_world_nearest_boundary_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside world-nearest-boundary inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['exactOrderOfRepresentedWorldOperands', 'outwardIntervalCertificates', 'exactDyadicFallback', 'boundedNearestSearch', 'sharedNearestSelection', 'closedHalfVoxelSupport', 'increasingIndexTies', 'preservesSourceSamples', 'preservesCoverage', 'boundedGeometryParameters', 'sameMetalTablesAllocation', 'preservesMaskCoordinates', 'shaderArtifactsUnchanged', 'conservativeStructuralDependencies', 'continuousCoordinatesOnlySearchHints', 'independentRationalOracle', 'probeManifestDiscoveryRefreshed'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim', 'decimalSourceGeometryClaim', 'performanceQualification', 'independentDICOMGeometryGateClosed', 'epsilonSnappingAdded'])
    return [] if valid else ['world-nearest-boundary ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'ExactBinary.swift': ['casesmall(UInt128)', 'casewide([UInt64])', 'storedExponent==0?-1074:storedExponent-1075', 'a.leadingZeroBitCount+b.leadingZeroBitCount>=128', 'lhs[index].subtractingReportingOverflow(b)', 'UInt128(a[i])*UInt128(b[j])+UInt128(result[i+j])+carry'], 'OutwardInterval.swift': ['lower.nextDown', 'upper.nextUp', 'iflower>0{return1}', 'ifupper<0{return-1}', 'ifisZero{return0}', 'ifa.isNaN||b.isNaN||c.isNaN||d.isNaN{return.entire}'], 'CartesianFrameCoordinateOrder.swift': ['ifletsign=difference.certifiedSign{returnsign*determinant.sign}', 'ExactBinary(point.x)-ExactBinary(origin.x)', 'ExactBinary(point.y)-ExactBinary(origin.y)', 'ExactBinary(point.z)-ExactBinary(origin.z)', '(ExactBinary(integer)+.half)*ExactBinary(scale)', '(numerator-exactBoundary*determinant).sign*determinant.sign'], 'NearestWorldVoxelProjection.swift': ['coordinate.compareToHalfInteger(after:-1,scale:spacing)>=0', 'coordinate.compareToHalfInteger(after:count-1,scale:spacing)<=0', 'coordinate.compareToHalfInteger(after:candidate-1,scale:spacing)>=0', 'coordinate.compareToHalfInteger(after:candidate,scale:spacing)<0', 'coordinate.compareToHalfInteger(after:middle,scale:spacing)>=0', 'lower+(upper-lower)/2'], 'ScalarVolumeSampler.swift': ['worldNearest.indices(at:point,hint:try?coordinates.indexPosition(of:point))', 'ifinterpolation==.nearest', 'returntrysampleVoxel(x:x,y:y,z:z,values:values)', 'returntrysample(at:voxelIndex(ofWorldPoint:point),interpolation:interpolation,values:values)'], 'MetalPlaneNearestCoordinates.swift': ['returnsampler.nearestVoxelIndices(atWorldPoint:point)', 'Self.inverseMayDepend(basis,indexAxis:axis,worldAxis:$0)&&components[$0]!=0', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-world-nearest-boundary':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_world_coordinate_precision_check', 'consolidation_world_nearest_boundary_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    # Existing scalar decoding, calibration, interpolation, masks, table packet,
    # admission and shaders are immutable except for these two query substitutions.
    path = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
    previous = git('show', BASE + ':' + path)
    expected = previous.replace(
        '    private let coordinates: VoxelCoordinateProjection',
        '    private let coordinates: VoxelCoordinateProjection\n    private let worldNearest: NearestWorldVoxelProjection').replace(
        '        self.component = component',
        '        self.component = component\n        worldNearest = NearestWorldVoxelProjection(geometry: volume.geometry)').replace(
        '    /// Uses the closed physical voxel support',
        '    package func nearestVoxelIndices(atWorldPoint point: FinitePoint3D) -> ScalarNearestVoxelIndices {\n'
        '        worldNearest.indices(at: point, hint: try? coordinates.indexPosition(of: point))\n    }\n\n'
        '    /// Uses the closed physical voxel support').replace(
        '        try sample(at: voxelIndex(ofWorldPoint: point), interpolation: interpolation, values: values)',
        '        if interpolation == .nearest {\n'
        '            let indices = nearestVoxelIndices(atWorldPoint: point)\n'
        '            guard let x = indices.x, let y = indices.y, let z = indices.z else { return nil }\n'
        '            return try sampleVoxel(x: x, y: y, z: z, values: values)\n        }\n'
        '        return try sample(at: voxelIndex(ofWorldPoint: point), interpolation: interpolation, values: values)')
    expected = expected.replace(
        '    public func voxelIndex(ofWorldPoint',
        '    /// Returns a rounded continuous coordinate. For world-space nearest selection,\n'
        '    /// sample the world point directly: rounding this coordinate may erase which\n'
        '    /// side of a voxel boundary the original point occupied.\n'
        '    public func voxelIndex(ofWorldPoint')
    if (root / path).read_text() != expected:
        errors.append('sampler changed outside shared world-nearest query')
    path = 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift'
    expected = git('show', BASE + ':' + path).replace(
        '_ = try sampler.voxelIndex(ofWorldPoint: grid.point(column: column, row: row, depthOffset: offset))',
        '_ = sampler.nearestVoxelIndices(atWorldPoint: try grid.point(column: column, row: row, depthOffset: offset))').replace(
        'return try sampler.nearestVoxelIndices(at: sampler.voxelIndex(ofWorldPoint: point))',
        'return sampler.nearestVoxelIndices(atWorldPoint: point)')
    if (root / path).read_text() != expected:
        errors.append('Metal changed outside shared world-nearest query')
    for path in PRODUCTION:
        source = (root / path).read_text()
        if not source.startswith('// SPDX-License-Identifier: MIT') or '#if !arch(arm64)' not in source:
            errors.append('source license or platform guard missing: ' + path)
    path = 'Tools/plane_presentation_probe.py'
    expected = git('show', BASE + ':' + path).replace(
        "'--configuration', configuration]",
        "'--configuration', configuration,\n             '--disable-build-manifest-caching']")
    if (root / path).read_text() != expected:
        errors.append('probe build changed outside source-discovery refresh')
    generated = command(root, sys.executable, 'Tools/generate_world_boundary_reference.py', '--check')
    if generated.returncode: errors.append('independent rational reference vectors differ')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_world_nearest_boundary_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('world-nearest-boundary checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-world-nearest-boundary-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-world-nearest-boundary', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
