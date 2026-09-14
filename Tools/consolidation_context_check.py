#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Shared context boundary and preserved arithmetic; historical checks replay at entry."""
from __future__ import annotations
import json
import re
import subprocess
from pathlib import Path
import consolidation_presentation_evidence_check as actual

ENTRY = '2e545cf3772b677b34849fe406ea63dc581cbb21'
ROOT = Path(__file__).resolve().parents[1]
CONTEXT = 'Sources/VoxeliaMetal/MetalRenderContext.swift'
OBSERVERS = 'Sources/VoxeliaMetal/MetalPresentationObservers.swift'
SESSION = actual.SESSION
EXECUTOR = actual.EXECUTOR
RECORD = 'Governance/CONSOLIDATION_RENDER_CONTEXT.json'
PROBE = 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/SharedContextProbe.swift'


def source_errors(sources: dict[str, str]) -> list[str]:
    errors = []
    for path, source in sources.items():
        imports = re.findall(r'(?m)^\s*(?:@unsafe\s+@preconcurrency\s+)?import\s+(\w+)', source)
        allowed = {'Dispatch', 'Foundation', 'Metal', 'QuartzCore', 'VoxeliaCore', 'VoxeliaSpatial', 'VoxeliaExecution',
                   'VoxeliaImaging', 'VoxeliaRendering', 'VoxeliaStorage'}
        if set(imports) - allowed: errors.append('context domain boundary differs: ' + path)
        for token in ['Task.detached', 'ReferenceScalarPlaneRenderer', 'NSView', 'AppKit',
                      'permitsScheduledFallback', 'permitsResidentScheduledFallback']:
            checked = source.split('public actor MetalVolumeExecutor {', 1)[-1] if path == EXECUTOR else source
            if token in checked: errors.append('parallel execution or inferred evidence: ' + token)
        if path != EXECUTOR and any(token in source for token in ['makeCommandQueue(', 'makeBuffer(', 'makeComputePipelineState(']):
            errors.append('resource creation outside common executor: ' + path)
    required = {
        CONTEXT: ['executor = try MetalVolumeExecutor()', 'ledger = BoundedResourceLedger(',
                  'residency = await executor.makeVolumeResidency(', 'weak var session:',
                  'entries.count < maximumSessionCount', 'entries[session.sessionIdentity] == nil',
                  'await session.closeAndDrain()', 'await executor.drainPresentationObservations()',
                  'try await residency.close()', 'resources.cumulativeReservedBytes != resources.cumulativeReleasedBytes',
                  'try await resources.history.release(ledger: ledger)', 'try await resources.ranges.release(ledger: ledger)'],
        SESSION: ['self.executor = context.executor', 'self.ledger = context.ledger', 'self.residency = context.residency',
                  'try context.register(self, target: target)', 'try context.requireOpen()',
                  'await executor.drainPresentationObservations(for: sessionIdentity)', 'context.unregister(sessionIdentity)',
                  'if closesContext, context.isOpen', 'guard closesContext else', 'guard state == .open else { return }',
                  'plane.viewport == target.descriptor.viewport', 'executeResidentScalarPlanePresentationFloat32(',
                  'workloadIdentity: plane.contentIdentity', 'await self?.recordOnGlass(',
                  'presentationEvidence: RenderPresentationEvidence? = nil'],
        OBSERVERS: ['entries.count < capacity', 'entry.task.cancel()', 'await entry.task.value',
                    'Task { [weak self]', 'await operation()', 'entries.removeValue(forKey: identifier)',
                    'owner == nil || $0.value.owner == owner'],
        EXECUTOR: ['let presentationObservers = MetalPresentationObservers()',
                   'await presentationObservers.start(owner: observationOwner)', 'await Self.pollOnGlass(',
                   'guard !Task.isCancelled else { return }', 'await onGlass(instant)',
                   'do { try await Task.sleep(for: interval) } catch { return }',
                   'throw MetalContractError.presentationTimeout'],
    }
    for path, tokens in required.items():
        for token in tokens:
            if token not in sources[path]: errors.append('ownership contract missing: ' + token)
    if 'MetalVolumeExecutor()' in sources[SESSION] or 'residency.close()' in sources[SESSION]:
        errors.append('viewport owns another executor or closes shared sources')
    return errors


def execution_errors(before: str, current: str) -> list[str]:
    errors = []
    begin = '  @unsafe\n  func present('
    old_prefix = before.split(begin)[0].replace(
        'public typealias OnGlassSink = @Sendable (RenderPresentedInstant) -> Void',
        'public typealias OnGlassSink = @Sendable (RenderPresentedInstant) async -> Void')
    new_prefix = current.split(begin)[0].replace('  let presentationObservers = MetalPresentationObservers()\n', '')
    if old_prefix != new_prefix: errors.append('volume execution changed outside observer ownership')
    end = '  func gpuDuration('
    if before.split(end)[1:] != current.split(end)[1:]: errors.append('volume arithmetic/resource helpers changed')
    strict = '    // The scheduled presentation is now eligible for display.'
    old_strict = before.split(strict)[1].split("  /// Delivers a scheduled frame's")[0]
    new_strict = current.split(strict)[1].split("  /// Delivers a scheduled frame's")[0]
    if old_strict != new_strict: errors.append('actual evidence contract changed')
    old_draw = before.split(begin)[1].split('    if evidence == .scheduled {')[0]
    new_draw = current.split(begin)[1].split('    if evidence == .scheduled {')[0]
    new_draw = new_draw.replace('    observationOwner: ExecutionSessionIdentity,\n', '')
    if old_draw != new_draw: errors.append('presentation encoding changed')
    return errors


def evaluate(root: Path) -> list[str]:
    def before(path):
        return subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root, text=True)
    sources = {p: (root / p).read_text() for p in [CONTEXT, OBSERVERS, SESSION, EXECUTOR]}
    errors = source_errors(sources) + execution_errors(before(EXECUTOR), sources[EXECUTOR])
    expected_frame = before(actual.FRAME).replace('frame: frame, lease: acquired, history: history,',
        'frame: frame, lease: acquired, observationOwner: ticket.sessionIdentity, history: history,')
    if expected_frame != (root / actual.FRAME).read_text(): errors.append('common drawable transaction changed')
    # These are immutable implementation and reference authorities, not a
    # second live checker that applies predecessor freezes to the new facade.
    frozen = [actual.TARGET, actual.EVIDENCE, actual.RECORD, actual.HISTORICAL_TEST, actual.VOLUME_PROBE,
              actual.plane.PRESENTATION, actual.plane.field.OWNER, actual.plane.field.EXECUTOR,
              actual.plane.field.UPLOAD, actual.plane.field.HANDLE, 'Package.swift', 'Shaders/VoxeliaVolume.metal',
              'Sources/VoxeliaMetal/MetalShaderArtifact.swift',
              'Tools/consolidation_presentation_evidence_check.py',
              'Tools/Tests/test_consolidation_presentation_evidence_check.py',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarPlanePresentationTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalFramePresentationTests.swift']
    for path in frozen:
        if before(path) != (root / path).read_text(): errors.append('preserved owner/reference changed: ' + path)
    # Historical registry witnesses admit exactly the three append-only codes.
    for name, old, new in [
        ('PA04InteractionTransactionTests.swift', 'allRows.count == 206', 'allRows.count == 209'),
        ('PH09ConsolidatedAcceptanceTests.swift', 'rows.count == 193', 'rows.count == 196')]:
        path = 'Tests/VoxeliaCoreFoundationTests/' + name
        if before(path).replace(old, new, 1) != (root / path).read_text():
            errors.append('refusal witness changed beyond new context count: ' + name)
    errors.extend(actual.plane.artifact_errors(root))
    errors.extend(actual.plane.probe_errors((root / actual.plane.PROBE).read_text()))
    probe = (root / PROBE).read_text()
    for token in ['context.makeSession(', 'session.submit(plane:', 'evidence: .onGlass',
                  'sessions[0].closeAndDrain()', 'context.closeAndDrain()',
                  'beforeClose.residency.lifetimePublicationCount == 1',
                  'beforeClose.residency.lifetimeReuseCount == 5',
                  'closed.presentationObservers.activeCount == 0', 'recorded == 5']:
        if token not in probe: errors.append('shared public presentation witness missing: ' + token)
    for token in ['@testable', 'nextDrawable(', 'makeCommandQueue(', 'CACurrentMediaTime()']:
        if token in probe: errors.append('shared probe bypasses Core: ' + token)
    record = json.loads((root / RECORD).read_text())
    if record.get('entryCoreRevision') != ENTRY or any(record.get(k) is not False for k in [
        'sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']):
        errors.append('shared context scope differs')
    return errors
