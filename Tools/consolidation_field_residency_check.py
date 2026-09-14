#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""One resource owner for volume and scalar fields; exact predecessor replay."""
from __future__ import annotations
import json
import re
import subprocess
from pathlib import Path
import consolidation_metal_plane_check as plane

ENTRY = 'bbe71d791970a506c326f259c6afcb2efe439e2c'
ROOT = Path(__file__).resolve().parents[1]
OWNER = 'Sources/VoxeliaMetal/MetalVolumeResidency.swift'
EXECUTOR = 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift'
UPLOAD = 'Sources/VoxeliaMetal/MetalScalarFieldSource.swift'
HANDLE = 'Sources/VoxeliaMetal/MetalResidentScalarField.swift'
RECORD = 'Governance/CONSOLIDATION_FIELD_RESIDENCY.json'
TAIL = '  private func validate(_ volume: NativeScalarVolume) throws {'


def boundaries(sources: dict[str, str]) -> list[str]:
    allowed = {
        OWNER: {'Foundation', 'Metal', 'VoxeliaCore', 'VoxeliaImaging', 'VoxeliaRendering', 'VoxeliaStorage'},
        EXECUTOR: {'Dispatch', 'Foundation', 'Metal', 'VoxeliaExecution', 'VoxeliaImaging', 'VoxeliaRendering', 'VoxeliaSpatial', 'VoxeliaStorage'},
        UPLOAD: {'Metal', 'VoxeliaCore', 'VoxeliaImaging'}, HANDLE: {'VoxeliaCore'},
    }
    errors = []
    for path, imports in allowed.items():
        source = sources.get(path, '')
        if set(re.findall(r'(?m)^\s*(?:@unsafe @preconcurrency )?import (\w+)', source)) != imports:
            errors.append('resource owner boundary differs: ' + path)
        for token in ['// SPDX-License-Identifier: MIT', '#if !arch(arm64)', 'os(visionOS)']:
            if token not in source: errors.append('platform/source guard missing: ' + path)
        for token in ['MTLCreateSystemDefaultDevice', 'makeCommandQueue(', 'BoundedResourceLedger(',
                      'LatestWinsExecutionGate(', 'RenderPresentationAuthority(', 'Task.detached',
                      'ReferenceScalarPlaneRenderer', 'CGImage']:
            if token in source: errors.append('additional execution/resource owner: ' + path + ':' + token)
    if re.search(r'\bactor\s+\w+', sources[EXECUTOR] + sources[UPLOAD] + sources[HANDLE]):
        errors.append('source or plane path introduced another actor')
    if re.findall(r'public (?:let|var) (\w+):', sources[HANDLE]) != ['contentIdentity'] or 'public func ' in sources[HANDLE]:
        errors.append('scalar handle exposes additional source/resource state')
    owner_code = re.sub(r'(?m)//[^\n]*', '', sources[OWNER])
    if re.findall(r'\bactor\s+(\w+)', owner_code) != ['MetalVolumeResidency']:
        errors.append('additional resource actor')
    return errors


def source_errors(sources: dict[str, str]) -> list[str]:
    errors = boundaries(sources)
    controls = {
        OWNER: ['private var entries: [MetalResidentResourceSlot: Entry]',
                'entries[.volume]', 'handle: handle.resourceIdentity', 'source.validateValues()',
                'exactlyValidatedScalarFieldIdentity != source.identity', 'source.byteCount <= device.maxBufferLength',
                'try unsafe source.fill(buffer)', 'unownedPermit = try await ledger.reserve(',
                'try? await ledger.release(unownedPermit)', 'expectedInputIdentity',
                'handle.inputIdentity == expectedInputIdentity', 'current.activeUses.insert(nextUse)',
                'current.activeUses.remove(useIdentity) != nil',
                'let shouldRelease = try finishResourceUse(', 'private func finishResourceUse(',
                'releasing.buffer = nil', 'physicalLifetime.liveAllocationCount == retainedBufferCount',
                'try await ledger.release(releasing.permit)', 'entries[slot] = nil',
                'isEvictingAll = true', 'defer { isEvictingAll = false }',
                'guard !isEvictingAll else', 'captured.append((slot, transition.observation))',
                'for (slot, _) in captured', 'return captured', 'if isPublishing { await waitForPublishing() }'],
        EXECUTOR: ['request.outputIntent == .offscreenReadback', 'request.outputProfile == .linearPremultipliedRGBA64',
                   'work <= maximumSampleCount', 'plan.lengths.dropFirst(includingSource ? 0 : 1)',
                   'actual <= permit.footprint.accountedBytes', 'try await ledger.release(permit)',
                   'try? await ledger.release(resourcePermit)', 'try await residency.release(use)',
                   'try? await residency.release(use)', 'expectedSourceIdentity: plan.source.identity',
                   'expectedDeviceRegistryID: deviceRegistryID', 'expectedLedgerIdentity: ledger.ledgerIdentity',
                   'private func executeBorrowedScalarPlane(', 'let lease = try await residency.borrow(use)',
                   'if resident == nil { try unsafe plan.source.fill(source) }',
                   'resident == nil ? [source] + frameBuffers : frameBuffers',
                   'residentField: resident?.useToken.handle', 'source = resident.buffer.buffer',
                   'encoder.setComputePipelineState(scalarPlanePipeline)', 'accountedSamples: plan.samples',
                   'commandQueue.makeCommandBuffer()', 'Self.finite(Double(scalar) - Double(previous))'],
        UPLOAD: ['encoder.append(field.fieldIdentity)', 'encoder.append(UInt64(component))',
                 'encoder.append(pipeline.contentIdentity)', 'if case .pipeline(let pipeline) = values',
                 'volume.storedValueExclusion.excludes(stored)', 'pipeline.apply(toStoredValue: stored)',
                 'private func forEachSample(', 'try forEachSample { _, _ in }',
                 'MetalWideScalarConversion.requireExact(value, converted: converted)',
                 'buffer.length >= byteCount', 'converted.isFinite', 'Task.checkCancellation()'],
        HANDLE: ['case scalarField(VoxeliaDigest)', 'slot: .volume', 'slot: .scalarField(sourceIdentity)',
                 'encoder.append(residencyIdentity.digest)', 'encoder.append(sourceIdentity)',
                 'encoder.append(generation)', 'encoder.append(deviceRegistryID)'],
    }
    for path, tokens in controls.items():
        for token in tokens:
            if token not in sources[path]: errors.append('resource control missing: ' + token)
    if 'storedInteger(' in sources[EXECUTOR] or 'func fillSource(' in sources[EXECUTOR]:
        errors.append('plane execution duplicates the shared corner upload')
    # The async release wrapper must not retain an Entry copy across teardown.
    wrapper = sources[OWNER].split('  private func releaseResourceUse(', 1)[-1].split('  private func finishResourceUse(', 1)[0]
    wrapper = re.sub(r'(?m)//[^\n]*', '', wrapper)
    if 'var current' in wrapper or 'entries[' in wrapper:
        errors.append('async release retains a resource entry')
    return errors


def conversion_errors(before: str, current: str) -> list[str]:
    if before.count(TAIL) != 1 or current.count(TAIL) != 1 or before.split(TAIL)[1] != current.split(TAIL)[1]:
        return ['preserved volume scalar conversion/upload changed']
    return []


def evaluate(root: Path) -> list[str]:
    sources = {p: (root / p).read_text() for p in [OWNER, EXECUTOR, UPLOAD, HANDLE]}
    errors = source_errors(sources)
    before = subprocess.check_output(['git', 'show', ENTRY + ':' + OWNER], cwd=root, text=True)
    errors.extend(conversion_errors(before, sources[OWNER]))
    if subprocess.run(['git', 'merge-base', '--is-ancestor', ENTRY, 'HEAD'], cwd=root, capture_output=True).returncode:
        errors.append('field residency predecessor ancestry differs')
    # Current artifact and volume-executor evidence remains checked directly.
    errors.extend(plane.artifact_errors(root))
    for path, checker in [('Shaders/VoxeliaVolume.metal', plane.shader_errors),
                          ('Sources/VoxeliaMetal/MetalVolumeExecutor.swift', plane.executor_errors)]:
        before = subprocess.check_output(['git', 'show', plane.ENTRY + ':' + path], cwd=root, text=True)
        errors.extend(checker(before, (root / path).read_text()))
    for path in ['Tools/consolidation_metal_plane_check.py', 'Tools/Tests/test_consolidation_metal_plane_check.py',
                 'Governance/CONSOLIDATION_METAL_PLANE.json', 'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift']:
        before = subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root)
        if before != (root / path).read_bytes(): errors.append('historical plane evidence changed: ' + path)
    record = json.loads((root / RECORD).read_text())
    if (record.get('entryCoreRevision') != ENTRY or record.get('sourceCopiedFromLegacy') is not False
        or record.get('qualificationClaim') is not False or record.get('surfacePresentationClaim') is not False
        or record.get('legacyDecommissioningClaim') is not False): errors.append('field residency scope record differs')
    return errors
