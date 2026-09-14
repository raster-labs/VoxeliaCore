#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Shared CPU/Metal plane mask execution; source and predecessor boundary verification."""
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
BASE = 'f8481ca67daf1477859cd936e358304e47b37a75'
RECORD = 'Governance/CONSOLIDATION_PLANE_MASKING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/MetalRenderSession.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/MetalRenderContext.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/MetalPlaneMasking.swift', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaRendering/RenderPlaneMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift'}
ALIGNMENT = {"MetalScalarPlanePresentationTests.swift": [("  private func attachmentPixels(", "  func attachmentPixels("), ("maximumSampleCount: UInt64(request.viewport.pixelCount))", "maximumSampleCount: UInt64(request.viewport.pixelCount) + UInt64(try request.masking?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0))")]}
BOUND = PRODUCTION | {'Tests/VoxeliaCoreFoundationTests/MetalScalarPlanePresentationTests.swift', 'Tests/VoxeliaCoreFoundationTests/MetalPlaneMaskTests.swift', 'Tests/VoxeliaCoreFoundationTests/PlaneMaskReferenceTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_plane_masking_check.py", "Tools/Tests/test_consolidation_plane_masking_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside plane-mask inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['packedMasks', 'sharedResidency', 'originalWorldGeometry', 'explicitMaskDepth', 'preservesScalarCoverage'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['mask ownership or qualification claim differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {
        'RenderPlaneMasking.swift': ['selection.contentIdentity', 'depth.contentIdentity', 'encoder.append(reduction.rawValue)',
            'multipliedReportingOverflow(by:depth.sampleCount)', 'MemoryLayout<BinaryVoxelMaskSampler>.stride',
            'masking.selection.appearances.reversed()', 'BinaryVoxelMaskSampler(mask:$0)',
            'masking.selection.visibleOutsideMask', 'tryTask.checkCancellation()'],
        'ScalarPlaneRenderRequest.swift': ['trymasking?.validate(grid:sampling.grid)',
            'masking?.maximumSampleCount(pixelCount:pixels)', 'masking?.samplerPayloadBytes', 'encoder.append(masking.contentIdentity)'],
        'ScalarPlaneExecutionResult.swift': ['masking?.maximumSampleCount(pixelCount:request.viewport.pixelCount)',
            'maximum.addingReportingOverflow(UInt64(maskSamples))'],
        'MetalPlaneMasking.swift': ['span.isFinite', 'masking.depth.sampleCount==1||span>0',
            'MetalVolumeMasking.rows(masking.selection,origin:grid.frame.origin)',
            'expectedDataIdentity:masking.selection.data.contentIdentity', 'expectedLedgerIdentity:ledger.ledgerIdentity'],
        'MetalScalarPlaneExecutor.swift': ['acquirePlaneMaskUse(request.masking,handle:residentMaskData',
            'try?awaitresidency.release(maskUse)', 'includingMasks:false', 'residentMask:maskLease',
            'encoder.setBuffer(mask??counts,offset:0,index:6)', 'controls[2].w|=0x100',
            'allocations.append(masking.selection.data.packedByteCount)'],
        'MetalScalarPlanePresentation.swift': ['acquirePlaneMaskUse(request.masking,handle:residentMaskData',
            'try?awaitresidency.release(maskUse)', 'includingMasks:false', 'residentMask:maskLease'],
        'MetalRenderContext.swift': ['residentMaskData:residentMaskData'],
        'MetalRenderSession.swift': ['residentMaskData:residentMaskData'],
        'ReferenceScalarPlaneRenderer.swift': ['ifalpha>0,letmasking', '!masking.allows(column:column,row:row)',
            'color.red*remaining+overlay.red*overlay.opacity', 'opaqueDisplayRGB=nil'],
        'VoxeliaVolume.metal': ['maskBytes[[buffer(6)]]', 'maskIndex>=float3(-0.5f)',
            'maskIndex<float3(maskDimensions)-0.5f', 'maskIndex-lower>=0.5f',
            'voxeliaPlaneMaskMembership(', 'alpha>0.0f&&(counts[2].w&0x100u)!=0u',
            'color=color*(1.0f-overlay.w)+overlay.xyz*overlay.w', 'counts[2].w&0xFFu', 'alpha==1.0f&&!tinted'],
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
    return [] if before == after else ['historical attachment helper changed beyond shared access and mask work allowance: ' + name]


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
    for name in ALIGNMENT:
        path = 'Tests/VoxeliaCoreFoundationTests/' + name
        errors += alignment_errors(name, git('show', BASE + ':' + path), (root / path).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C32-shared-plane-mask-rendering':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_volume_masking_check', 'consolidation_plane_masking_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_plane_masking_check.py')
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
    print(json.dumps({'gate': 'core-plane-masking', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
