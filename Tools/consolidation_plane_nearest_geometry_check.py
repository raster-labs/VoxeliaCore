#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Shared Imaging nearest geometry in bounded Metal parameters; preserved predecessor verification."""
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
BASE = 'de0813bda9803b241c60f2d55ace15c879e12551'
RECORD = 'Governance/CONSOLIDATION_PLANE_NEAREST_GEOMETRY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json'}
BOUND = {'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Tests/VoxeliaCoreFoundationTests/MetalPlaneNearestGeometryTests.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_plane_nearest_geometry_check.py", "Tools/Tests/test_consolidation_plane_nearest_geometry_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside plane-nearest-geometry inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['sharedImagingNearestSelection', 'closedHalfVoxelSupport', 'retainsLinearSampling', 'preservesSourceSamples', 'preservesCoverage', 'boundedGeometryParameters', 'sameMetalTablesAllocation', 'preservesMaskCoordinates', 'preservesCPUWorldQuery'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim', 'exactGeometricTruthClaim', 'performanceQualification', 'independentDICOMGeometryGateClosed'])
    return [] if valid else ['plane-nearest-geometry ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'VoxeliaVolume.metal': ['planeNearestAddressSample(samples,tables,counts,pixel,index)', 'ulong(sampleIndex)*counts[1].x*counts[1].y', 'if(address==0xffffffffu)return{0.0f,0.0f,false}', 'counts[3u+stages+(counts[0].w==0u?1u:0u)]', 'sample=planePreciseSample(samples,dimensions,precise)'], 'MetalScalarPlaneExecutor.swift': ['Self.sum(max(1,tableCount),coordinateRows)', 'Self.product(allTableRows,16)', 'tryunsafenearestCoordinates?.fill(buffer,startWord:nearestStartWord)'], 'MetalPlaneNearestCoordinates.swift': ['inverse[axis*4+$0]!=0&&components[$0]!=0', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'sampler.nearestVoxelIndices(at:sampler.voxelIndex(ofWorldPoint:point))', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)'], 'ScalarVolumeSampler.swift': ['x:Self.bracket(index.x,count:dimensions.x)?.nearest', 'y:Self.bracket(index.y,count:dimensions.y)?.nearest', 'z:Self.bracket(index.z,count:dimensions.z)?.nearest']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-plane-nearest-geometry':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_nearest_precision_check', 'consolidation_plane_nearest_geometry_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    shader = root / 'Shaders/VoxeliaVolume.metal'
    shader_hash = hashlib.sha256(shader.read_bytes()).hexdigest()
    if shader_hash not in (root / 'Sources/VoxeliaMetal/MetalShaderArtifact.swift').read_text():
        errors.append('shader authority differs')
    for platform in ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']:
        prefix = root / 'Sources/VoxeliaMetal/Resources/Metal' / ('VoxeliaVolume-' + platform)
        manifest = json.loads(prefix.with_suffix('.manifest.json').read_text())
        if manifest.get('sourceSha256') != shader_hash or manifest.get('metallibSha256') != hashlib.sha256(prefix.with_suffix('.metallib').read_bytes()).hexdigest():
            errors.append('shader artifact binding differs: ' + platform)
    # Retain all shader code outside the nearest helper, selector and mask
    # control offset. In particular volume and linear arithmetic are unchanged.
    before = git('show', BASE + ':Shaders/VoxeliaVolume.metal')
    after = shader.read_text()
    old_start = before.index('// Nearest selection compares the residual')
    old_end = before.index('kernel void voxeliaScalarPlane(', old_start)
    new_start = after.index('// Source addresses follow the shared Imaging world query.')
    new_end = after.index('kernel void voxeliaScalarPlane(', new_start)
    restored = after[:new_start] + before[old_start:old_end] + after[new_end:]
    old_start = before.index('        const device float4 *low =', old_end)
    old_end = before.index('        if (!sample.inside', old_start)
    new_start = restored.index('        VoxeliaTrilinearSample sample;', restored.index('kernel void voxeliaScalarPlane('))
    new_end = restored.index('        if (!sample.inside', new_start)
    restored = restored[:new_start] + before[old_start:old_end] + restored[new_end:]
    restored = restored.replace('counts[3u + stages + (counts[0].w == 0u ? 1u : 0u)]', 'counts[3u + stages]')
    if restored != before: errors.append('shader changed outside nearest geometry and mask descriptor offset')
    path = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
    previous_sampler = git('show', BASE + ':' + path)
    sampler = (root / path).read_text()
    start = sampler.index('/// Per-axis nearest selection')
    end = sampler.index('/// Shared domain-neutral sampling mechanism', start)
    sampler = sampler[:start] + sampler[end:]
    start = sampler.index('    public func nearestVoxelIndices(')
    end = sampler.index('    /// Uses the closed physical voxel support', start)
    sampler = sampler[:start] + sampler[end:]
    if sampler != previous_sampler: errors.append('existing CPU sampling behavior changed')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_plane_nearest_geometry_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('plane-nearest-geometry checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-plane-nearest-geometry-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-plane-nearest-geometry', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
