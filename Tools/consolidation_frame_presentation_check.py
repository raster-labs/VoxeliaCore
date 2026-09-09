#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""One drawable transaction; preserve source residency and rendering arithmetic."""
from __future__ import annotations
import json
import re
import subprocess
from pathlib import Path
import consolidation_field_residency_check as field

ENTRY = '9a78e1ad1500d10e54f67fe56b89a18faceea047'
ROOT = Path(__file__).resolve().parents[1]
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
PRESENTER = 'Sources/VoxeliaMetal/MetalFramePresentation.swift'
RECORD = 'Governance/CONSOLIDATION_FRAME_PRESENTATION.json'


def preserved_executor(source: str) -> str:
    for start, end in [
        ('  public func executePresentation(', '  public func executeResidentPresentation('),
        ('  private func performResidentPresentationWork(', '  private func validate(_ request: RenderRequest)'),
    ]:
        if source.count(start) != 1 or source.count(end) != 1:
            raise ValueError('presentation transaction boundary missing')
        a, b = source.index(start), source.index(end)
        source = source[:a] + source[b:]
    for before, after in [
        ('  private final class PreparedPresentationFrame:', '  final class PreparedPresentationFrame:'),
        ('  private struct PresentedFrame {', '  struct PresentedFrame {'),
        ('  private func present(\n', '  func present(\n'),
    ]:
        source = source.replace(before, after)
    return source


def executor_errors(before: str, source: str) -> list[str]:
    errors = []
    if preserved_executor(before) != preserved_executor(source):
        errors.append('rendering arithmetic, allocation or presentation encoding changed')
    if source.count('try await unsafe presentCompletedFrame(') != 2:
        errors.append('both volume paths must call the common transaction')
    for token in ['presentationAuthority.admit(', 'presentationAuthority.recordPresented(',
                  'presentationAuthority.commitForPresentation(', 'target.acquire(']:
        if token in source: errors.append('duplicate drawable transaction: ' + token)
    for token in ['private func performTransientPresentationWork(',
                  'let decision = try await unsafe performTransientPresentationWork(',
                  'try await ledger.release(resourcePermit)',
                  'usesTargetScheduledFallback: true',
                  'permitsResidentScheduledFallback: scheduled.ticket.generation.rawValue > 1']:
        if token not in source: errors.append('frame ownership/scheduling control missing: ' + token)
    return errors


def presenter_errors(source: str) -> list[str]:
    errors = []
    imports = set(re.findall(r'(?m)^\s*(?:@unsafe @preconcurrency )?import (\w+)', source))
    if imports != {'Metal', 'VoxeliaExecution', 'VoxeliaRendering'}:
        errors.append('presentation boundary differs')
    for token in ['// SPDX-License-Identifier: MIT', '#if !arch(arm64)', 'os(visionOS)',
                  'result: RenderExecutionResult', 'CompletedRenderExecution(permit: completionPermit, result: result)',
                  'case .suppressed(let reason): return .executionSuppressed(reason)',
                  'case .suppressed(let reason): return .presentationSuppressed(reason)',
                  'try Task.checkCancellation()', 'expectedDeviceRegistryID: deviceRegistryID',
                  'usesTargetScheduledFallback && acquired.permitsScheduledFallback',
                  'presentationPermit, at: presentation.instant, evidence: presentation.evidence',
                  'abandonPresentationCommit(committedPermit)', 'await target.invalidate()',
                  'try? await target.finish(drawableID: drawableLease.drawableID)']:
        if token not in source: errors.append('common transaction control missing: ' + token)
    for token in ['executionGate.completionDecision(', 'executionGate.outputDecision(',
                  'presentationAuthority.admit(', 'presentationAuthority.commitForPresentation(',
                  'presentationAuthority.recordPresented(', 'target.acquire(', 'try await unsafe present(']:
        if source.count(token) != 1: errors.append('transaction authority must occur once: ' + token)
    code = re.sub(r'(?m)//[^\n]*', '', source)
    if re.search(r'\b(public|actor)\b', code): errors.append('internal presentation helper exposes ownership')
    for token in ['MTLCreateSystemDefaultDevice', 'makeCommandQueue(', 'BoundedResourceLedger(',
                  'LatestWinsExecutionGate(', 'RenderPresentationAuthority(', 'ledger.reserve(',
                  'ledger.release(', 'Task.detached', 'CGImage', 'ReferenceScalarPlaneRenderer']:
        if token in source: errors.append('additional owner or fallback: ' + token)
    return errors


def evaluate(root: Path) -> list[str]:
    before = subprocess.check_output(['git', 'show', ENTRY + ':' + EXECUTOR], cwd=root, text=True)
    errors = executor_errors(before, (root / EXECUTOR).read_text())
    errors.extend(presenter_errors((root / PRESENTER).read_text()))
    # All source conversion, plane compute, residency and prior witnesses stay
    # identical to the verified predecessor. Its complete field checker is also
    # replayed at that revision by conformance, never against changed execution.
    frozen = [field.OWNER, field.EXECUTOR, field.UPLOAD, field.HANDLE, field.RECORD,
              'Tools/consolidation_field_residency_check.py',
              'Tools/Tests/test_consolidation_field_residency_check.py',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
              'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift',
              'Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift',
              'Tests/VoxeliaCoreFoundationTests/PostPH12PresentationTargetTests.swift',
              'Shaders/VoxeliaVolume.metal']
    for path in frozen:
        baseline = subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root)
        if baseline != (root / path).read_bytes(): errors.append('preserved owner source/evidence changed: ' + path)
    errors.extend(field.plane.artifact_errors(root))
    if subprocess.run(['git', 'merge-base', '--is-ancestor', ENTRY, 'HEAD'], cwd=root, capture_output=True).returncode:
        errors.append('common presentation predecessor ancestry differs')
    record = json.loads((root / RECORD).read_text())
    if record.get('entryCoreRevision') != ENTRY or any(record.get(k) is not False for k in [
        'sourceCopiedFromLegacy', 'qualificationClaim', 'planeSurfacePresentationClaim', 'legacyDecommissioningClaim']):
        errors.append('common presentation scope differs')
    return errors
