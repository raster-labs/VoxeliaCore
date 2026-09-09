#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Scalar plane display uses the existing source owner and drawable transaction."""
from __future__ import annotations
import hashlib
import json
import re
import subprocess
from pathlib import Path
import consolidation_frame_presentation_check as frame
import consolidation_field_residency_check as field

ENTRY = 'aa8e1ee685039ca7a2212045aab0f91a66e1df18'
ROOT = Path(__file__).resolve().parents[1]
PRESENTATION = 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift'
RECORD = 'Governance/CONSOLIDATION_PLANE_PRESENTATION.json'
PROBE = 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/Probe.swift'


def executor_errors(before: str, current: str) -> list[str]:
    expected = before.replace('  private let presentationPipeline: any MTLRenderPipelineState',
        '  private let presentationPipeline: any MTLRenderPipelineState\n  private let encodedSRGB8PresentationPipeline: any MTLRenderPipelineState')
    expected = expected.replace('    self.device = device', '''    guard let encodedFragment = library.makeFunction(
      name: MetalShaderAuthority.encodedSRGB8FragmentEntryPoint)
    else { throw MetalContractError.shaderEntryPointMissing }
    presentationDescriptor.fragmentFunction = encodedFragment
    do {
      encodedSRGB8PresentationPipeline = try device.makeRenderPipelineState(
        descriptor: presentationDescriptor)
    } catch { throw MetalContractError.presentationPipelineUnavailable }
    self.device = device''', 1)
    expected = expected.replace('    let actualAllocatedBytes: UInt64\n    private let retainedBuffers:',
        '    let actualAllocatedBytes: UInt64\n    let displayEncoding: MetalFrameDisplayEncoding\n    private let retainedBuffers:')
    expected = expected.replace('      trackedAllocationCount: Int = 0\n',
        '      trackedAllocationCount: Int = 0,\n      displayEncoding: MetalFrameDisplayEncoding = .linearWithSpatialDither\n')
    expected = expected.replace('      self.retainedBuffers = retainedBuffers',
        '      self.displayEncoding = displayEncoding\n      self.retainedBuffers = retainedBuffers')
    expected = expected.replace('    encoder.setRenderPipelineState(presentationPipeline)', '''    switch frame.displayEncoding {
    case .linearWithSpatialDither: encoder.setRenderPipelineState(presentationPipeline)
    case .quantizedSRGB8: encoder.setRenderPipelineState(encodedSRGB8PresentationPipeline)
    }''')
    return [] if current == expected else ['volume execution changed beyond the explicit display encoding']


def presentation_errors(source: str, compute: str) -> list[str]:
    errors = []
    imports = set(re.findall(r'(?m)^import (\w+)', source))
    if imports != {'VoxeliaExecution', 'VoxeliaRendering', 'VoxeliaStorage'}:
        errors.append('plane display owner boundary differs')
    for token in ['request.outputIntent == .presentationOnly',
                  'request.outputProfile == .displayPremultipliedRGBA8',
                  'expectedSourceIdentity: plan.source.identity', 'expectedDeviceRegistryID: deviceRegistryID',
                  'expectedLedgerIdentity: ledger.ledgerIdentity', 'try await ledger.reserve(',
                  'let decision = try await performBorrowedScalarPlanePresentation(',
                  'physical.liveAllocationCount == 0', '!physical.hasAccountingViolation',
                  'try await ledger.release(permit)', 'try await residency.release(use)',
                  'try? await ledger.release(resourcePermit)', 'try? await residency.release(use)',
                  'let lease = try await residency.borrow(use)', 'renderScalarPlaneFloat32(',
                  'result: .scalarPlane(result)', 'output: .presentationCompleted',
                  'presentCompletedFrame(', 'targetDescriptor: targetDescriptor, evidence: evidence, onGlass: onGlass',
                  '#if !arch(arm64)', 'os(visionOS)', 'Task.checkCancellation()']:
        if token not in source: errors.append('plane presentation control missing: ' + token)
    code = re.sub(r'(?m)//[^\n]*', '', source)
    for token in ['MTLCreateSystemDefaultDevice', 'makeCommandQueue(', 'BoundedResourceLedger(',
                  'LatestWinsExecutionGate(', 'RenderPresentationAuthority(', 'Task.detached',
                  'outputPixels(', 'binary64Bytes(', 'CGImage', 'ReferenceScalarPlaneRenderer',
                  'permitsResidentScheduledFallback:', 'usesTargetScheduledFallback:', 'MTLBuffer']:
        if token in code: errors.append('alternate owner, fallback or public resource escape: ' + token)
    if re.search(r'\bactor\s+', code): errors.append('plane display introduced another actor')
    body = compute.split('  func renderScalarPlaneFloat32(', 1)[-1].split('/// Small immutable metadata', 1)[0]
    for token in ['encoder.setBuffer(counts, offset: plan.errorRow * 16, index: 5)',
                  'guard fault == 0', 'throw ScalarPlaneContractError.invalidMappedIntensity',
                  'encoding = .quantizedSRGB8', 'trackedAllocationCount: physicalLifetime == nil ? 0 : (resident == nil ? 5 : 4)']:
        if token not in body: errors.append('compute/display boundary missing: ' + token)
    for token in ['outputPixels(', 'binary64Bytes(', 'RenderReadback(', 'ledger.release(']:
        if token in body: errors.append('prepared frame reads image pixels or releases its owner: ' + token)
    for token in ['errorRow = controls.count', 'controls.append(.zero)',
                  'UInt32(request.rounding.rawValue) + 1']:
        if token not in compute: errors.append('explicit output/fault control missing: ' + token)
    return errors


def shader_errors(before: str, source: str) -> list[str]:
    errors = []
    marker = field.plane.MARKER
    if source.count(marker) != 1 or source.split(marker)[0] != before.split(marker)[0]:
        errors.append('existing volume, reconstruction or dither shader changed')
    for token in ['atomic_store_explicit(error, 1u, memory_order_relaxed)',
                  'device atomic_uint *error [[buffer(5)]]', 'counts[2].w == 1u ? rint(scaled) : floor(scaled + 0.5f)',
                  '? mappedColor : planeEncodedRGB(result.xyz)', 'result = codes / 255.0f',
                  'fragment float4 voxeliaEncodedSRGB8Fragment(',
                  'return float4(planeLinearRGB(encoded.xyz), encoded.w)']:
        if token not in source: errors.append('display quantization/fault control missing: ' + token)
    fragment = source.split('fragment float4 voxeliaEncodedSRGB8Fragment(', 1)[-1]
    if re.findall(r'buffer\((\d)\)', fragment) != ['0', '1']:
        errors.append('plane display fragment must bind only pixels and neutral extent')
    return errors


def artifact_errors(root: Path) -> list[str]:
    errors = []
    digest = hashlib.sha256((root / 'Shaders/VoxeliaVolume.metal').read_bytes()).hexdigest()
    authority = (root / 'Sources/VoxeliaMetal/MetalShaderArtifact.swift').read_text()
    if digest not in authority or 'encodedSRGB8FragmentEntryPoint = "voxeliaEncodedSRGB8Fragment"' not in authority:
        errors.append('plane display shader authority differs')
    entries = ['voxeliaVolumeRaycast', 'voxeliaPresentationVertex', 'voxeliaPresentationFragment',
               'voxeliaDisplayFragment', 'voxeliaScalarPlane', 'voxeliaEncodedSRGB8Fragment']
    for platform, target in [('macos', 'air64-apple-macos15.0'), ('ios', 'air64-apple-ios18.0'),
                             ('ios-simulator', 'air64-apple-ios18.0-simulator'),
                             ('tvos', 'air64-apple-tvos18.0'), ('visionos', 'air64-apple-xros2.0')]:
        base = root / 'Sources/VoxeliaMetal/Resources/Metal' / ('VoxeliaVolume-' + platform)
        manifest = json.loads(Path(str(base) + '.manifest.json').read_text())
        if (manifest.get('sourceSha256') != digest or manifest.get('entryPoints') != entries
                or manifest.get('target') != target or manifest.get('schemaVersion') != '1.0.0'
                or manifest.get('compiler') != 'Apple metal 32023.864 (Metal Toolchain 17C7003j)'
                or manifest.get('metallibSha256') != hashlib.sha256(Path(str(base) + '.metallib').read_bytes()).hexdigest()):
            errors.append('plane display artifact differs: ' + platform)
    return errors


def probe_errors(source: str) -> list[str]:
    errors = []
    for token in ['static func main() {', 'catch {', 'exit(EXIT_FAILURE)',
                  '--test-failure-reporting', 'throw MetalContractError.presentationTimeout',
                  'app.run()', 'evidence: .scheduled', 'observation.presented.evidence == .onGlass',
                  'observation.presented.presentedInstant.nanoseconds > 0',
                  'resources.activeReservationCount == 0', 'retained.livePhysicalAllocationCount == 0']:
        if token not in source: errors.append('probe lifecycle/evidence control missing: ' + token)
    if 'static func main() throws' in source or 'fatalError(' in source:
        errors.append('probe errors can escape main as a crash')
    for token in ['makeCommandQueue(', 'nextDrawable(', 'ReferenceScalarPlaneRenderer', '@testable', 'VoxeliaValidation']:
        if token in source: errors.append('probe bypasses public Core presentation: ' + token)
    return errors


def evaluate(root: Path) -> list[str]:
    def before(path: str) -> str:
        return subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root, text=True)
    sources = {p: (root / p).read_text() for p in [field.OWNER, field.EXECUTOR, field.UPLOAD, field.HANDLE]}
    errors = field.source_errors(sources)
    errors.extend(executor_errors(before(frame.EXECUTOR), (root / frame.EXECUTOR).read_text()))
    errors.extend(frame.presenter_errors((root / frame.PRESENTER).read_text()))
    shared = (root / frame.PRESENTER).read_text()
    encoding = '''/// Encoding of the prepared pixel buffer, distinct from the target attachment.
enum MetalFrameDisplayEncoding: Sendable {
  case linearWithSpatialDither
  case quantizedSRGB8
}

'''
    if shared.replace(encoding, '', 1) != before(frame.PRESENTER):
        errors.append('common drawable transaction changed')
    errors.extend(presentation_errors((root / PRESENTATION).read_text(), sources[field.EXECUTOR]))
    errors.extend(shader_errors(before('Shaders/VoxeliaVolume.metal'), (root / 'Shaders/VoxeliaVolume.metal').read_text()))
    errors.extend(artifact_errors(root))
    errors.extend(probe_errors((root / PROBE).read_text()))
    frozen = [field.OWNER, field.UPLOAD, field.HANDLE, field.RECORD, frame.RECORD,
              'Tools/consolidation_frame_presentation_check.py',
              'Tools/Tests/test_consolidation_frame_presentation_check.py',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalFramePresentationTests.swift',
              'Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift',
              'Tests/VoxeliaCoreFoundationTests/PostPH12PresentationTargetTests.swift', 'Package.swift']
    for path in frozen:
        if before(path) != (root / path).read_text(): errors.append('preserved owner/evidence changed: ' + path)
    record = json.loads((root / RECORD).read_text())
    if record.get('entryCoreRevision') != ENTRY or any(record.get(k) is not False for k in [
        'sourceCopiedFromLegacy', 'qualificationClaim', 'firstDrawablePresentationClaim', 'legacyDecommissioningClaim']):
        errors.append('plane display successor scope differs')
    return errors
