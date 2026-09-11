#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compensated plane coordinates; generic shared sampler and exact predecessor verification."""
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
BASE = 'dd839a5277d25c7f3071f46f00076d6f0715266c'
RECORD = 'Governance/CONSOLIDATION_PLANE_PRECISION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/MetalPlaneCoordinatePrecision.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json'}
BOUND = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Tests/VoxeliaCoreFoundationTests/MetalPlaneCoordinatePrecisionTests.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/MetalPlaneCoordinatePrecision.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_plane_precision_check.py", "Tools/Tests/test_consolidation_plane_precision_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside scalar-statistics inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['compensatedCoordinates', 'explicitDepthStep', 'sharedCellSampler', 'retainsNearestPath', 'accountsParameterBytes', 'preservesSourceGeometry', 'preservesScalarValues'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['statistics ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {
        'MetalPlaneCoordinatePrecision.swift': [
            'sampling.sampleCount==1?0:', '(sampling.lastOffset-sampling.firstOffset)/Double(sampling.sampleCount-1)',
            'finite(value-Double(finite(value)))', 'guardconverted.isFiniteelse',
            'low(sampling.firstOffset),low(sampling.lastOffset),stepHigh,low(step)'],
        'MetalScalarPlaneExecutor.swift': ['ifsampling.interpolation==.linear',
            'rows+=tryMetalPlaneCoordinatePrecision.rows(', 'Self.product(rows.count,16)',
            'lettransform=trysampling.field.volume.geometry.indexToWorld.inverted()',
            'controls[2].w|=0x100', 'try?awaitresidency.release(maskUse)'],
        'VoxeliaVolume.metal': ['#pragmaclangfpreassociate(off)contract(off)',
            'fma(a.high,b.high,-product)', 'error-(high-sum)', 'error-(high-product)',
            'planeCoordinateMultiply(depth,offset)', 'sample==sampleCount-1u',
            '(position.high==rim)&(position.low>0.0f)', '(position.high==-0.5f)&(position.low<0.0f)',
            'constfloat3fraction=(high-float3(base))+low', 'trilinearCell(samples,dimensions,base,fraction)',
            '!all(isfinite(precise.high))||!all(isfinite(precise.low))',
            'counts[0].w==0u?0u:5u', 'if(counts[0].w==0)']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-plane-coordinate-precision':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_statistics_check', 'consolidation_plane_precision_check')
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
    # The original volume sampler retains its coordinate path and exact weighted
    # cell arithmetic. Only the common cell loop moves into a shared helper.
    before = git('show', BASE + ':Shaders/VoxeliaVolume.metal')
    after = shader.read_text()
    loop = before[before.index('    float accumulated = 0.0f;'):before.index('\nstatic float4 classify(')]
    if after.count(loop) != 1:
        errors.append('shared cell arithmetic differs from predecessor')
    start = before.index('static VoxeliaTrilinearSample trilinear(')
    prefix = before[start:before.index('    float accumulated = 0.0f;')]
    if prefix + '    return trilinearCell(samples, dimensions, base, fraction);\n}\n' not in after:
        errors.append('volume coordinate construction changed')
    nearest = before[before.index('        if (counts[0].w == 0) {'):before.index('        } else sample = trilinear(samples, dimensions, position);')]
    if nearest not in after: errors.append('nearest sampling changed')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_plane_precision_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('statistics checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-statistics-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-plane-precision', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
