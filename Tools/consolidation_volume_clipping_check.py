#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded world-space clipping through the one Core CPU/Metal volume path."""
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
from consolidation_voxel_region_check import execution_errors as region_execution_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'c904e2dbd9ee4f9edc53a5c78beaa11e266e5e30'
RECORD = 'Governance/CONSOLIDATION_VOLUME_CLIPPING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SWIFT = {
    'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift',
    'Sources/VoxeliaInteraction/InteractionRenderState.swift',
    'Sources/VoxeliaMetal/MetalContractError.swift',
    'Sources/VoxeliaMetal/MetalRefusalRegistry.swift',
    'Sources/VoxeliaMetal/MetalShaderArtifact.swift',
    'Sources/VoxeliaMetal/MetalVolumeClipping.swift',
    'Sources/VoxeliaMetal/MetalVolumeExecutor.swift',
    'Sources/VoxeliaRendering/ParallelCameraClipping.swift',
    'Sources/VoxeliaRendering/RenderScene.swift',
    'Sources/VoxeliaRendering/RenderVolumeClipping.swift',
    'Sources/VoxeliaSpatial/SpatialClipping.swift',
    'Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift',
    'Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift',
    'Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift',
    'Tests/VoxeliaCoreFoundationTests/SpatialClippingTests.swift',
    'Tests/VoxeliaCoreFoundationTests/VolumeClippingRenderingTests.swift',
}
ARTIFACTS = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-' + p + suffix
             for p in ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']
             for suffix in ['.manifest.json', '.metallib']}
ALLOWED = SWIFT | ARTIFACTS | {RECORD, LEDGER, 'AGENTS.md', 'Shaders/VoxeliaVolume.metal',
    'Scripts/lint.sh', 'Scripts/conformance.sh', 'Tools/consolidation_volume_clipping_check.py',
    'Tools/Tests/test_consolidation_volume_clipping_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside reviewed region implementation']


def package_errors(before, after):
    return [] if before == after else ['package graph changed during clipping migration']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and record.get('shaderChanged') is True
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['region boundary or qualification scope differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def execution_errors(shader, cpu, scene, state, metal):
    errors = region_execution_errors(shader, cpu, scene, state, metal)
    shader, cpu, scene, state, metal = map(compact, [shader, cpu, scene, state, metal])
    required = [
        ('hasClipping=(sampleOptions&4u)!=0u', shader),
        ('if(hasClipping&&!voxeliaClippingContains(displacement,vectors+10u+(hasRegion?2u:0u))){travelled+=sampleLength;continue;}', shader),
        ('ifletclipping,try!clipping.contains(point){travelled+=sampleLengthcontinue}', cpu),
        ('region:region,clipping:clipping', cpu),
        ('encoder.append("volume-clipping.v1")', scene),
        ('publicletclipping:RenderVolumeClipping?', state),
        ('ifletclipping{encoder.append(clipping.contentIdentity)}', state),
        ('+(tryMetalVolumeClipping.rows(request.scene.clipping,origin:request.scene.volume.geometry.frame.origin)).count', metal),
    ]
    errors += ['clipping invariant missing: ' + token for token, source in required if token not in source]
    if scene.count('self.clipping=clipping') != 3 or scene.count('ifletclipping{encoder.append(clipping.contentIdentity)}') != 3:
        errors.append('every scene initializer and presentation identity must bind clipping')
    if metal.count('+(tryMetalVolumeClipping.rows(request.scene.clipping,origin:geometry.frame.origin))') != 2 or metal.count(
            '+(request.scene.clipping==nil?0:4)') != 2:
        errors.append('resident and nonresident clipping packing differ')
    return errors


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
                              + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED): errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in SWIFT:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += package_errors(git('show', BASE + ':Package.swift'), (root / 'Package.swift').read_text())
    read = lambda p: (root / p).read_text()
    errors += execution_errors(read('Shaders/VoxeliaVolume.metal'), read('Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift'),
        read('Sources/VoxeliaRendering/RenderScene.swift'), read('Sources/VoxeliaInteraction/InteractionRenderState.swift'),
        read('Sources/VoxeliaMetal/MetalVolumeExecutor.swift'))
    shader_hash = hashlib.sha256((root / 'Shaders/VoxeliaVolume.metal').read_bytes()).hexdigest()
    if shader_hash != record.get('shaderSHA256') or shader_hash not in read('Sources/VoxeliaMetal/MetalShaderArtifact.swift'):
        errors.append('shader source authority differs')
    for manifest in sorted(p for p in ARTIFACTS if p.endswith('.json')):
        old = json.loads(git('show', BASE + ':' + manifest)); current = json.loads(read(manifest))
        library = manifest.replace('.manifest.json', '.metallib')
        expected = dict(old, sourceSha256=shader_hash, metallibSha256=hashlib.sha256((root / library).read_bytes()).hexdigest())
        if current != expected: errors.append('artifact manifest or entry point differs: ' + manifest)
    old_test = git('show', BASE + ':Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift')
    expected_test = old_test.replace('      .deviceRegionNotRepresentable,', '      .deviceRegionNotRepresentable,\n      .deviceClippingNotRepresentable,', 1).replace(
        '"VOX-MTL-046",', '"VOX-MTL-046", "VOX-MTL-047",', 1)
    if read('Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift') != expected_test: errors.append('historical device witness changed beyond refusal enumeration')
    for name, before, after in [
        ('PH09ConsolidatedAcceptanceTests.swift', 'rows.count == 197', 'rows.count == 198'),
        ('PA04InteractionTransactionTests.swift', 'allRows.count == 210', 'allRows.count == 211'),
    ]:
        path = 'Tests/VoxeliaCoreFoundationTests/' + name
        old = git('show', BASE + ':' + path)
        if old.count(before) != 1 or read(path) != old.replace(before, after):
            errors.append('historical witness differs beyond the one added refusal count: ' + name)
    old_ledger = json.loads(git('show', BASE + ':' + LEDGER)); ledger = json.loads(read(LEDGER))
    items = ledger.get('items', [])
    if len(items) != len(old_ledger['items']) + 1 or items[:-1] != old_ledger['items'] or dict(ledger, items=old_ledger['items']) != old_ledger or items[-1].get('id') != 'C30-volume-clipping':
        errors.append('conceptual reuse history differs')
    if not read('AGENTS.md').startswith(git('show', BASE + ':AGENTS.md')): errors.append('historical authority rewritten')
    for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        if read(script) != git('show', BASE + ':' + script).replace('consolidation_voxel_region_check', 'consolidation_volume_clipping_check'):
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-clipping-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--no-local', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['predecessor clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode: return errors + ['predecessor checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr)
                    errors.append('exact predecessor gate failed')
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']): raise SystemExit(2)
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)})); raise SystemExit(2)
    print(json.dumps({'gate': 'core-volume-clipping', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    raise SystemExit(bool(errors))
