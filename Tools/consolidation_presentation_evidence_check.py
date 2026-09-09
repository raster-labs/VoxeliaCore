#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Actual drawable timestamps, explicit scheduling, and no host-visibility inference."""
from __future__ import annotations
import json
import re
import subprocess
from pathlib import Path
import consolidation_plane_presentation_check as plane

ENTRY = '9a05a23f340e363d727fec6b255d79846012c76c'
ROOT = Path(__file__).resolve().parents[1]
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
FRAME = 'Sources/VoxeliaMetal/MetalFramePresentation.swift'
TARGET = 'Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift'
SESSION = 'Sources/VoxeliaMetal/MetalRenderSession.swift'
EVIDENCE = 'Sources/VoxeliaRendering/RenderPresentation.swift'
RECORD = 'Governance/CONSOLIDATION_PRESENTATION_EVIDENCE.json'
VOLUME_PROBE = 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/VolumeSessionProbe.swift'
HISTORICAL_TEST = 'Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift'
SUPERSESSION = 'Superseded by packaged volume-session witnesses requiring actual drawable timestamps'


def runtime(source: str) -> str:
    code = '\n'.join(line for line in source.splitlines() if not line.lstrip().startswith('//'))
    return re.sub(r'\s+', ' ', code).strip()


def expected(path: str, source: str) -> str:
    if path == EXECUTOR:
        source = source.replace('    history: MetalPresentationHistory? = nil\n  ) async throws -> MetalDirectPresentationDecision',
                                '    history: MetalPresentationHistory? = nil,\n    evidence: RenderPresentationEvidence = .onGlass,\n    onGlass: OnGlassSink? = nil\n  ) async throws -> MetalDirectPresentationDecision', 1)
        source = source.replace('        targetDescriptor: targetDescriptor, history: history, historyBuffer: historyBuffer)',
                                '        targetDescriptor: targetDescriptor, history: history, historyBuffer: historyBuffer,\n        evidence: evidence, onGlass: onGlass)', 1)
        source = source.replace('    historyBuffer: (any MTLBuffer)?\n  ) async throws -> MetalDirectPresentationDecision',
                                '    historyBuffer: (any MTLBuffer)?,\n    evidence: RenderPresentationEvidence,\n    onGlass: OnGlassSink?\n  ) async throws -> MetalDirectPresentationDecision', 1)
        source = source.replace('      target: target, targetDescriptor: targetDescriptor, history: historyBuffer)',
                                '      target: target, targetDescriptor: targetDescriptor, history: historyBuffer,\n      evidence: evidence, onGlass: onGlass)', 1)
        source = source.replace('      permitsResidentScheduledFallback: scheduled.ticket.generation.rawValue > 1,\n      usesTargetScheduledFallback: true, evidence: evidence, onGlass: onGlass)',
                                '      evidence: evidence, onGlass: onGlass)')
        source = source.replace('    permitsResidentScheduledFallback: Bool = false,\n', '')
        source = source.replace('    let observationAttempts = permitsResidentScheduledFallback ? 4 : 250\n    for _ in 0..<observationAttempts {',
                                '    for _ in 0..<250 {')
        start = source.index('    if presentedSeconds == nil, permitsResidentScheduledFallback {')
        end = source.index('    guard let seconds = presentedSeconds else {', start)
        source = source[:start] + source[end:]
    elif path == FRAME:
        source = source.replace('    permitsResidentScheduledFallback: Bool = false,\n    usesTargetScheduledFallback: Bool = false,\n', '')
        source = source.replace('        permitsResidentScheduledFallback:\n          permitsResidentScheduledFallback\n          || (usesTargetScheduledFallback && acquired.permitsScheduledFallback),\n', '')
        source = source.replace('    var drawableLease: MetalPresentationDrawableLease?', '''    #if targetEnvironment(simulator)
      guard evidence == .scheduled else { throw MetalContractError.presentedTimeUnavailable }
    #endif
    var drawableLease: MetalPresentationDrawableLease?''')
    elif path == TARGET:
        source = source.replace('#if os(macOS)\n  @unsafe @preconcurrency import AppKit\n#endif\n', '')
        source = source.replace('  let permitsScheduledFallback: Bool\n', '')
        source = source.replace('    drawableID: UInt64,\n    permitsScheduledFallback: Bool\n', '    drawableID: UInt64\n')
        source = source.replace('    self.permitsScheduledFallback = permitsScheduledFallback\n', '')
        source = source.replace('      drawableID: drawableID,\n      permitsScheduledFallback: isVisiblyHosted', '      drawableID: drawableID')
        start = source.index('  private var isVisiblyHosted: Bool {')
        end = source.index('  func finish(drawableID:', start)
        source = source[:start] + source[end:]
    elif path == SESSION:
        source = source.replace('    historyDirective: RenderPresentationHistoryDirective = .blend\n  ) async throws -> MetalRenderSessionFrameDecision',
                                '    historyDirective: RenderPresentationHistoryDirective = .blend,\n    presentationEvidence: RenderPresentationEvidence? = nil\n  ) async throws -> MetalRenderSessionFrameDecision', 1)
        source = source.replace('        mode == .interactive ? policy.configuration.interactivePresentationEvidence : .onGlass',
                                '        presentationEvidence\n        ?? (mode == .interactive ? policy.configuration.interactivePresentationEvidence : .onGlass)', 1)
    elif path != EVIDENCE:
        raise ValueError('unknown changed production source')
    return source


def source_errors(path: str, before: str, current: str) -> list[str]:
    errors = []
    if runtime(current) != runtime(expected(path, before)):
        errors.append('source changed beyond strict evidence and explicit session selection: ' + path)
    if path in [EXECUTOR, FRAME, TARGET]:
        for token in ['permitsResidentScheduledFallback', 'usesTargetScheduledFallback',
                      'permitsScheduledFallback', 'isVisiblyHosted', 'NSView', 'AppKit']:
            if token in current: errors.append('host/generation evidence inference remains: ' + token)
    return errors


def witness_errors(before: str, current: str, probe: str) -> list[str]:
    errors = []
    expected_test = before
    for name in ['visible physical session records interactive and settled timing on one allocation',
                 'visible physical session returns scheduled interactive evidence and on-glass settled evidence']:
        expected_test = expected_test.replace('@Test("' + name + '")',
            '@Test("' + name + '", .disabled("' + SUPERSESSION + '"))')
    if current != expected_test: errors.append('historical physical witness bodies changed beyond exact supersession traits')
    for token in ['presentationEvidence: .scheduled', 'interactive.presentation.presented.evidence == interactiveEvidence',
                  '$0.generation == interactive.timing.generation && $0.instant.nanoseconds > 0',
                  'guard actualInteractive else', 'settled.presentation.presented.evidence == .onGlass',
                  'settled.presentation.presented.presentedInstant.nanoseconds > 0',
                  'settled.presentation.result.sceneIdentity == changed.contentIdentity',
                  'beforeClose.residency.lifetimePublicationCount == 1',
                  'beforeClose.residency.lifetimeReuseCount == 4',
                  'frames.allSatisfy(releasedFourBuffers)', 'beforeClose.presentation.recordedTotal == 4',
                  r'beforeClose.retainedTimingObservations.map(\.evidence) == expectedEvidence',
                  'closed.resources.activeReservationCount == 0', 'secondClose.state == .closed',
                  'session.closeAndDrain()']:
        if token not in probe: errors.append('positive session/resource witness missing: ' + token)
    for token in ['makeCommandQueue(', 'nextDrawable(', 'VoxeliaValidation', '@testable', 'CACurrentMediaTime()']:
        if token in probe: errors.append('probe bypasses public Core evidence: ' + token)
    return errors


def evaluate(root: Path) -> list[str]:
    def before(path: str) -> str:
        return subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root, text=True)
    errors = []
    for path in [EXECUTOR, FRAME, TARGET, SESSION, EVIDENCE]:
        errors.extend(source_errors(path, before(path), (root / path).read_text()))
    errors.extend(witness_errors(before(HISTORICAL_TEST), (root / HISTORICAL_TEST).read_text(), (root / VOLUME_PROBE).read_text()))
    errors.extend(plane.probe_errors((root / plane.PROBE).read_text()))
    errors.extend(plane.artifact_errors(root))
    # All compute, source conversion, ownership and numerical witnesses are
    # identical to the plane presentation predecessor. Only evidence changes.
    frozen = [plane.PRESENTATION, plane.RECORD, plane.field.OWNER, plane.field.EXECUTOR,
              plane.field.UPLOAD, plane.field.HANDLE, 'Package.swift',
              'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift',
              'Tools/consolidation_plane_presentation_check.py',
              'Tools/Tests/test_consolidation_plane_presentation_check.py',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarPlanePresentationTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalFramePresentationTests.swift',
              'Tests/VoxeliaCoreFoundationTests/PostPH12PresentationTargetTests.swift']
    for path in frozen:
        if before(path) != (root / path).read_text(): errors.append('preserved plane/owner source changed: ' + path)
    scripts = (root / 'Scripts/test.sh').read_text()
    for token in ['MetalPresentationEvidenceTests.physicalStrictSession', 'MetalPresentationEvidenceTests.physicalScheduledSession',
                  'MetalScalarPlanePresentationTests.physicalPlanePresentation', 'validate_isolated_swift_test_xunit.py']:
        if token not in scripts: errors.append('isolated positive display gate missing: ' + token)
    if 'PA04MetalRenderSessionTests.visible' in scripts:
        errors.append('superseded physical host remains a current gate')
    record = json.loads((root / RECORD).read_text())
    if record.get('entryCoreRevision') != ENTRY or any(record.get(k) is not False for k in [
        'sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']):
        errors.append('actual evidence successor scope differs')
    return errors
