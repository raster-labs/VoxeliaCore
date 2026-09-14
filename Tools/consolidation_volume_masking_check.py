#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Shared CPU/Metal mask execution; source and predecessor boundary verification."""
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
BASE = 'c4bc0933e0a14395009d4afcad57129610a43463'
RECORD = 'Governance/CONSOLIDATION_VOLUME_MASKING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {
    'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift',
    'Sources/VoxeliaInteraction/InteractionRenderState.swift',
    *['Sources/VoxeliaRendering/' + name + '.swift' for name in [
        'RenderScene', 'RenderVolumeMasking', 'RenderingContractError', 'RenderingRefusalRegistry']],
    *['Sources/VoxeliaMetal/' + name + '.swift' for name in [
        'MetalContractError', 'MetalRefusalRegistry', 'MetalRenderContext', 'MetalRenderSession',
        'MetalResidentScalarField', 'MetalResidentMaskData', 'MetalShaderArtifact',
        'MetalVolumeExecutor', 'MetalVolumeResidency', 'MetalVolumeMasking']],
    *['Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-' + platform + extension
      for platform in ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']
      for extension in ['.manifest.json', '.metallib']],
}
ALIGNMENT = {
    'PA04InteractionTransactionTests.swift': [('allRows.count == 215', 'allRows.count == 218')],
    'PH09ConsolidatedAcceptanceTests.swift': [('rows.count == 202', 'rows.count == 205')],
    'PH08ResourcePerformanceTests.swift': [('RenderingRefusalRegistry.all.count == 55', 'RenderingRefusalRegistry.all.count == 57'),
        ('VOX-REN-055', 'VOX-REN-057')],
    'PostPH12PresentationTargetTests.swift': [('RenderingRefusalRegistry.all.count == 55', 'RenderingRefusalRegistry.all.count == 57')],
    'PH08MetalDeviceTests.swift': [('      .deviceClippingNotRepresentable,',
        '      .deviceClippingNotRepresentable,\n      .deviceMaskingNotRepresentable,'),
        ('"VOX-MTL-046", "VOX-MTL-047",', '"VOX-MTL-046", "VOX-MTL-047", "VOX-MTL-048",')],
}
TEST = 'Tests/VoxeliaCoreFoundationTests/VolumeMaskRenderingTests.swift'
BOUND = PRODUCTION | {TEST} | {'Tests/VoxeliaCoreFoundationTests/' + p for p in ALIGNMENT}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_volume_masking_check.py', 'Tools/Tests/test_consolidation_volume_masking_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside volume-mask inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['packedMasks', 'sharedResidency', 'originalWorldGeometry'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['mask ownership or qualification claim differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {
        'RenderVolumeMasking.swift': ['masks.allSatisfy({$0.geometry==first.geometry})',
            'bytes.partialValue<=maximumPackedBytes', 'masking.appearances.reversed()',
            'BinaryVoxelMaskSampler(mask:$0)', 'masking.visibleOutsideMask'],
        'MetalResidentMaskData.swift': ['data.packedByteCount', 'mask.storage.byte(at:index)',
            'UInt32(exactly:byteCount)', 'Task.checkCancellation()'],
        'MetalVolumeResidency.swift': ['publishImmutableField(source,slot:.maskData(source.identity))',
            'preflightImmutableField(source,slot:.maskData(source.identity))',
            'expectedInputIdentity:expectedDataIdentity'],
        'MetalVolumeExecutor.swift': ['maskUseToken=tryawaitresidency.acquire(residentMaskData,',
            'maskLease=tryawaitresidency.borrow(maskUseToken)',
            'tryawaitresidency.release(token)', 'try?awaitresidency.release(maskUseToken)',
            'request.scene.masking?.appearances.isEmpty==false?nil:blockRanges',
            'allocations.append((masking.data.packedByteCount,.storageModeShared))',
            'encoder.setBuffer(maskLease?.buffer.buffer??countBuffer,offset:0,index:6)'],
        'ReferenceVolumeRenderer.swift': ['maskSampler.allows(point)',
            'maskSampler?.appearance(at:point)'],
        'VoxeliaVolume.metal': ['maskBytes[[buffer(6)]]',
            'maskIndex>=float3(-0.5f)', 'maskIndex<float3(maskDimensions)-0.5f',
            'maskIndex-lower>=0.5f', 'style>0u;--style',
            'scalar.inside&&scalar.coverage>0.0f', 'classified.w*=scalar.coverage'],
    }
    errors = []
    for name, tokens in required.items():
        errors += [name + ': missing invariant ' + token for token in tokens if token not in source[name]]
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender', 'fatalError(']:
            if token in value: errors.append(name + ': prohibited dependency or unchecked failure')
    for name, value in sources.items():
        if re.search(r"\btry!", re.sub(r"(?m)//[^\n]*", "", value)):
            errors.append(name + ": forced try is prohibited")
    return errors


def alignment_errors(name, before, after):
    for a, b in ALIGNMENT[name]: before = before.replace(a, b)
    return [] if before == after else ['historical witness changed beyond refusal alignment: ' + name]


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
    names = ['RenderVolumeMasking.swift', 'MetalResidentMaskData.swift', 'MetalVolumeResidency.swift',
        'MetalVolumeExecutor.swift', 'ReferenceVolumeRenderer.swift', 'VoxeliaVolume.metal']
    errors += source_errors({Path(p).name: (root / p).read_text() for p in PRODUCTION if Path(p).name in names})
    for name in ALIGNMENT:
        path = 'Tests/VoxeliaCoreFoundationTests/' + name
        errors += alignment_errors(name, git('show', BASE + ':' + path), (root / path).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C32-shared-volume-mask-rendering':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_categorical_fields_check', 'consolidation_volume_masking_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_volume_masking_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('mask checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-mask-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-volume-masking', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
