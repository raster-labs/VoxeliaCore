#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Nearest plane boundary selection through compensated coordinates; preserved predecessor verification."""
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
BASE = '03a07f79787be70da9f01c5ba8363dbe60ab44df'
RECORD = 'Governance/CONSOLIDATION_PLANE_NEAREST_PRECISION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib'}
BOUND = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Tests/VoxeliaCoreFoundationTests/MetalPlaneNearestPrecisionTests.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_plane_nearest_precision_check.py", "Tools/Tests/test_consolidation_plane_nearest_precision_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside plane-nearest-precision inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['compensatedNearestCoordinates', 'residualHalfIndexComparison', 'closedHalfVoxelSupport', 'retainsLinearSampling', 'preservesSourceSamples', 'preservesCoverage', 'accountsNearestResidualRows', 'preservesMaskCoordinates'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim', 'binary64EquivalenceClaim', 'generalNearestParityClosed'])
    return [] if valid else ['plane-nearest-precision ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'VoxeliaVolume.metal': ['staticVoxeliaTrilinearSampleplanePreciseNearestSample(', '((position.high-cell)-0.5f)+position.low', 'distance>=0.0f', 'position.high==-0.5f)&(position.low<0.0f)', 'position.high==rim)&(position.low>0.0f)', 'isExcludedSample(value)?VoxeliaTrilinearSample{0.0f,0.0f,false}', 'counts[0].w==0u?planePreciseNearestSample(samples,dimensions,precise):planePreciseSample(samples,dimensions,precise)', 'vectors+6u+stages+5u', '!all(isfinite(precise.high))||!all(isfinite(precise.low))'], 'MetalScalarPlaneExecutor.swift': ['rows+=tryMetalPlaneCoordinatePrecision.rows(', 'Self.product(rows.count,16)']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-plane-nearest-precision':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_scalar_precision_check', 'consolidation_plane_nearest_precision_check')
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
    # The successor changes only the nearest helper, plane sample selection,
    # and the mask packet offset. All volume and linear reconstruction stays exact.
    before = git('show', BASE + ':Shaders/VoxeliaVolume.metal')
    after = shader.read_text()
    helper_start = after.index('// Nearest selection compares the residual')
    helper_end = after.index('kernel void voxeliaScalarPlane(', helper_start)
    restored = after[:helper_start] + after[helper_end:]
    marker = 'kernel void voxeliaScalarPlane('
    old_start = before.index('    const float3 base =', before.index(marker))
    old_end = before.index('        if (!sample.inside', old_start)
    new_start = restored.index('    float reduced =', restored.index(marker))
    new_end = restored.index('        if (!sample.inside', new_start)
    restored = restored[:new_start] + before[old_start:old_end] + restored[new_end:]
    restored = restored.replace('vectors + 6u + stages + 5u',
        'vectors + 6u + stages + (counts[0].w == 0u ? 0u : 5u)', 1)
    if restored != before: errors.append('shader changed outside nearest selection and mask offset')
    host_path = 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift'
    previous_host = git('show', BASE + ':' + host_path)
    host = (root / host_path).read_text()
    old_start = previous_host.index('    if sampling.interpolation == .linear {')
    old_end = previous_host.index('    if let masking = request.masking {', old_start)
    new_start = host.index('    // Both interpolation modes need the residual')
    new_end = host.index('    if let masking = request.masking {', new_start)
    if host[:new_start] + previous_host[old_start:old_end] + host[new_end:] != previous_host:
        errors.append('host changed outside coordinate parameter admission')
    if 'if sampling.interpolation' in host[new_start:new_end]:
        errors.append('nearest residual rows omitted')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_plane_nearest_precision_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('plane-nearest-precision checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-plane-nearest-precision-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-plane-nearest-precision', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
