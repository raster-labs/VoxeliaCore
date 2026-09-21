#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Scalar overlay candidate; CPU/GPU integration, no product qualification claim."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '684875bd08ee6b43293428e710f3016eeb551a73'
SOURCE = 'Sources/VoxeliaRendering/RenderScalarOverlay.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ScalarOverlayContractTests.swift'
RECORD = 'Governance/CONSOLIDATION_SCALAR_OVERLAY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
STACK = 'Sources/VoxeliaRendering/RenderScalarPlaneOverlays.swift'
RASTER = 'Sources/VoxeliaRendering/ScalarRasterRenderRequest.swift'
PLANE = 'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift'
CPU = 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift'
METAL = 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift'
RESULT = 'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift'
UPLOAD = 'Sources/VoxeliaMetal/MetalScalarOverlaySource.swift'
RESIDENCY = 'Sources/VoxeliaMetal/MetalVolumeResidency.swift'
PACKET = 'Sources/VoxeliaMetal/MetalScalarOverlayPlan.swift'
SHADER = 'Shaders/VoxeliaVolume.metal'
AUTHORITY = 'Sources/VoxeliaMetal/MetalShaderArtifact.swift'
CONTEXT = 'Sources/VoxeliaMetal/MetalRenderContext.swift'
SESSION = 'Sources/VoxeliaMetal/MetalRenderSession.swift'
PRESENTATION = 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift'
PLATFORMS = ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']
ARTIFACTS = {f'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{p}.{suffix}'
             for p in PLATFORMS for suffix in ['metallib', 'manifest.json']}
BOUND = {SOURCE, TEST, STACK, RASTER, PLANE, CPU, METAL, RESULT, UPLOAD, RESIDENCY, PACKET,
    SHADER, AUTHORITY, CONTEXT, SESSION, PRESENTATION,
    'Sources/VoxeliaMetal/MetalResidentScalarField.swift',
    'Sources/VoxeliaMetal/MetalResidentScalarOverlayData.swift',
    'Sources/VoxeliaMetal/MetalScalarFieldSource.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarOverlayUploadTests.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarOverlayRenderingTests.swift'} | ARTIFACTS
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_scalar_overlay_check.py', 'Tools/Tests/test_consolidation_scalar_overlay_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside scalar overlay inventory']


def contract_errors(source):
    errors = source_errors({SOURCE: source})
    required = ['if let assessment { guard volume.geometry == assessment.geometry', 'mapping.outputRange == .normalized',
        'volume.storage.count.addingReportingOverflow(assessment?.storage.count ?? 0)',
        '!bytes.overflow, bytes.partialValue <= maximumRetainedBytes',
        'ScalarVolumeSampler(volume: volume, component: component)',
        'sampler.nearestVoxelIndices(atWorldPoint: point)',
        'if let assessment = overlay.assessment', 'assessment.contains(x: x, y: y, z: z)',
        'overlay.volume.storedValueExclusion.excludes(value)',
        'overlay.mapping.apply(to: Double(value))', 'overlay.color.opacity * strength',
        'if let assessment { encoder.append(assessment.fieldIdentity) } else { encoder.append(UInt8(0)) }',
        'encoder.append(mapping.contentIdentity)',
        'encoder.append(volume.sourceIdentity.digest)', 'try Task.checkCancellation()',
        'case unassessed', 'case excluded', 'case outsideSource', 'public let storedValue: Int64']
    code = compact(source)
    errors += ['missing scalar overlay invariant: ' + token for token in required if compact(token) not in code]
    return errors


def record_errors(record):
    expected = dict(additiveAPI=True, exactStoredValue=True, independentAssessment=True,
        explicitNormalizedMapping=True, rendererIntegrated=True, shaderArtifactsUnchanged=False,
        cpuReferenceIntegrated=True, metalIntegrated=True, retainedContextIntegrated=True,
        productAdopted=False, qualificationClaim=False)
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(type(record.get(k)) is type(v) and record[k] == v for k, v in expected.items())
    return [] if valid else ['scalar overlay claims differ']


def upload_errors(source):
    required = ['try unsafe fill(buffer, byteOffset: 0)',
        'byteOffset.addingReportingOverflow(byteCount)',
        'byteOffset >= 0', 'byteOffset.isMultiple(of: MemoryLayout<Float>.alignment)',
        '!end.overflow, end.partialValue <= buffer.length',
        'buffer.contents().advanced(by: byteOffset).bindMemory(',
        'try forEachSample { index, value in unsafe pointer[index] = value }']
    return ['missing upload invariant: ' + token for token in required
            if compact(token) not in compact(source)]


def overlay_upload_errors(source):
    required = ['MetalResidentUploadSource', 'values: .stored',
        'key.append(source.identity)', 'key.append(mask.fieldIdentity)',
        'mask == nil ? Int(UInt32.max) : maskOffset', 'guard let assessment = entry.assessment else { continue }',
        'unique[digest] == nil', '!nextScalar.overflow, !nextMask.overflow, !total.overflow',
        'total.partialValue <= maximumByteCount', 'UInt32(exactly: total.partialValue) != nil',
        'unique.keys.sorted', 'entry.source.validateValues()',
        'entry.source.fill(buffer, byteOffset: entry.scalarByteOffset)',
        'buffer.length >= byteCount', 'try Task.checkCancellation()']
    errors = source_errors({UPLOAD: source})
    errors += ['missing overlay upload invariant: ' + token for token in required
               if compact(token) not in compact(source)]
    for style in ['.mapping', '.color', '.depthOffset']:
        if style in source:
            errors.append('style affects immutable upload: ' + style)
    return errors


def residency_errors(source):
    required = ['publishImmutableField(source, slot: .scalarOverlayData(source.identity))',
        'preflightImmutableField(source, slot: .scalarOverlayData(source.identity))',
        'residentScalarOverlayDataCount: entries.filter',
        'func acquire(_ handle: MetalResidentScalarOverlayDataHandle',
        'func borrow(_ useToken: MetalResidentScalarOverlayDataUseToken)',
        'func release(_ useToken: MetalResidentScalarOverlayDataUseToken)',
        'func clear(_ handle: MetalResidentScalarOverlayDataHandle)',
        'case (.scalarOverlayData, _): false', 'case (_, .scalarOverlayData): true']
    return ['missing overlay residency invariant: ' + token for token in required
            if compact(token) not in compact(source)]


def packet_errors(source):
    required = ['MetalPlaneNearestCoordinates(sampling)',
        'firstOffset: layer.depthOffset, lastOffset: layer.depthOffset, sampleCount: 1',
        'interpolation: .nearest, values: .stored',
        '!next.overflow, !bytes.overflow, bytes.partialValue <= maximumCoordinateBytes',
        'entry.scalarByteOffset / 4', 'entry.assessmentByteOffset',
        'parameters.x.isFinite, parameters.y.isFinite',
        'window.width == 1 || parameters.y > 1',
        'try validateStart(startWord)', 'bytes.partialValue <= buffer.length',
        'coordinates[index].fill(buffer, startWord: startWord + starts[index])']
    return source_errors({PACKET: source}) + ['missing overlay packet invariant: ' + token
            for token in required if compact(token) not in compact(source)]


def shader_errors(source):
    required = ['scalarOverlayBytes [[buffer(7)]]', 'alpha > 0.0f && (counts[2].w & 0x800u)',
        'if (control[1].y != 0xffffffffu)',
        'planeNearestAddress(tables, control[0].xyz', 'address == 0xffffffffu',
        'scalarOverlayBytes[control[1].y + address / 8u]',
        '(assessment & (1u << (address % 8u))) == 0u', 'if (isExcludedSample(value)) continue',
        'planeDisplayStage(value, control[2], style[0], tables) * style[1].w',
        'color = color * (1.0f - strength) + style[1].xyz * strength']
    return ['missing overlay shader invariant: ' + token for token in required
            if compact(token) not in compact(source)]


def retained_errors(sources):
    errors = []
    for path in [METAL, PRESENTATION]:
        for token in ['acquirePlaneOverlayUse(plan.scalarOverlays, handle: residentScalarOverlayData',
                      'includingOverlays: false',
                      'if let token = overlayUse { try await residency.release(token); overlayUse = nil }',
                      'if let overlayUse { try? await residency.release(overlayUse) }',
                      'overlayLease = try await residency.borrow(overlayUse)', 'residentOverlay: overlayLease']:
            if compact(token) not in compact(sources[path]):
                errors.append('missing retained overlay invariant: ' + path + ': ' + token)
    for path in [CONTEXT, SESSION]:
        if 'residentScalarOverlayData: residentScalarOverlayData' not in sources[path]:
            errors.append('missing overlay forwarding: ' + path)
    for operation in ['preflightScalarOverlayData', 'publishScalarOverlayData']:
        section = sources[CONTEXT].split('public func ' + operation, 1)[-1].split('\n  public func ', 1)[0]
        for token in ['try beginSourceOperation()', 'defer { finishSourceOperation() }', 'try requireOpen()']:
            if token not in section:
                errors.append('overlay source operation not joined: ' + operation)
    return errors


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / path).is_file() or (root / path).is_symlink() for path in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += contract_errors((root / SOURCE).read_text())
    upload_path = 'Sources/VoxeliaMetal/MetalScalarFieldSource.swift'
    upload = (root / upload_path).read_text()
    errors += upload_errors(upload)
    errors += overlay_upload_errors((root / UPLOAD).read_text())
    residency = (root / RESIDENCY).read_text()
    errors += residency_errors(residency)
    errors += packet_errors((root / PACKET).read_text())
    shader = (root / SHADER).read_text()
    errors += shader_errors(shader)
    errors += retained_errors({p: (root / p).read_text() for p in [METAL, PRESENTATION, CONTEXT, SESSION]})
    shader_digest = hashlib.sha256((root / SHADER).read_bytes()).hexdigest()
    if shader_digest not in (root / AUTHORITY).read_text():
        errors.append('runtime shader authority differs')
    for platform in PLATFORMS:
        stem = root / f'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{platform}'
        manifest = json.loads(Path(str(stem) + '.manifest.json').read_text())
        if manifest['sourceSha256'] != shader_digest or manifest['metallibSha256'] != hashlib.sha256(Path(str(stem) + '.metallib').read_bytes()).hexdigest():
            errors.append('shader manifest binding differs: ' + platform)
    predecessor_residency = git('show', BASE + ':' + RESIDENCY)
    # Preserve the owner's complete atomic publication transaction byte-for-byte.
    start, end = '  private func publishImmutableField(', '  /// Exact prospective source-buffer footprint'
    if residency.split(start, 1)[1].split(end, 1)[0] != predecessor_residency.split(start, 1)[1].split(end, 1)[0]:
        errors.append('historical atomic publication transaction changed')
    if upload.split('  private func forEachSample', 1)[1] != git('show', BASE + ':' + upload_path).split('  private func forEachSample', 1)[1]:
        errors.append('historical sample conversion changed')
    errors += integration_errors({p: (root / p).read_text() for p in [STACK, RASTER, PLANE, CPU, METAL, RESULT]})
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C48-scalar-overlay':
        errors.append('reuse history differs')
    if dict(ledger, items=prior['items']) != prior:
        errors.append('reuse metadata differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_copy_check',
            'consolidation_scalar_overlay_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-overlay-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--shared', '--dissociate', '--no-checkout',
                       str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr, flush=True)
                    errors.append('reference failed: ' + script)
    return errors


def integration_errors(sources):
    required = {
        STACK: ['layers.count <= maximumLayers', 'sum.partialValue <= maximumRetainedBytes',
            'MemoryLayout<RenderScalarOverlaySampler>.stride', 'encoder.append(layer.overlay.contentIdentity)',
            'encoder.append(layer.depthOffset)', 'pixelCount.multipliedReportingOverflow(by: pairs.partialValue)'],
        RASTER: ['scalarOverlays: RenderScalarPlaneOverlays? = nil',
            'scalarOverlays?.validate(geometry: sampling.geometry)', 'encoder.append(scalarOverlays.contentIdentity)'],
        PLANE: ['scalarOverlays: scalarOverlays', 'request.scalarOverlays?.maximumSampleCount(pixelCount: pixels)',
            'request.scalarOverlays?.samplerPayloadBytes', '!extraOverflow, !samplerOverflow'],
        CPU: ['if alpha > 0, let selection = request.scalarOverlays',
            'depthOffset: selection.layers[layer].depthOffset', 'overlays[layer].sample(atWorldPoint: point)',
            'value.appearance.opacity > 0'],
        METAL: ['!overlayOverflow', 'completeWork <= maximumSampleCount',
            'index == plan.maskAllocationIndex && !includingMasks',
            'scalarOverlays?.coordinateWordCount', 'allocations.append(scalarOverlays.source.byteCount)',
            'encoder.setBuffer(overlayBuffer ?? counts, offset: 0, index: 7)',
            'transientMasks + transientOverlays', 'scalarOverlays?.fillCoordinates(buffer, startWord: overlayCoordinateStartWord)'],
        RESULT: ['request.scalarOverlays?.maximumSampleCount(pixelCount: request.viewport.pixelCount)',
            '!overflow, !totalOverflow, !extraOverflow'],
    }
    # The frozen renderer already contains boolean negation after `try`.
    # Whitespace compaction otherwise misidentifies that exact expression as try!.
    errors = source_errors({p: s.replace('try !masking.allows', 'try masking.allows')
                            for p, s in sources.items()})
    for path, tokens in required.items():
        errors += ['missing scalar integration invariant: ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-scalar-overlay', 'errors': errors}))
    sys.exit(bool(errors))
