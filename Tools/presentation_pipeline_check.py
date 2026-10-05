#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded actual-positive presentation, ordered submission and exact predecessor preservation."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'f3be5b4e5d10cb332f6f0ebae453cb96c62f784b'
RECORD = 'Governance/PRESENTATION_PIPELINE.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
PIPELINE = 'Sources/VoxeliaRendering/RenderPresentationPipeline.swift'
AUTHORITY = 'Sources/VoxeliaRendering/RenderPresentation.swift'
FRAME = 'Sources/VoxeliaMetal/MetalFramePresentation.swift'
TARGET = 'Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift'
SESSION = 'Sources/VoxeliaMetal/MetalRenderSession.swift'
SCALAR = 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift'
PRODUCTION = {EXECUTOR, PIPELINE, AUTHORITY, FRAME, TARGET, SESSION, SCALAR}
BOUND = PRODUCTION | {
    'Tests/VoxeliaCoreFoundationTests/RenderPresentationPipelineTests.swift',
    'Tests/VoxeliaCoreFoundationTests/RenderPresentationPipelineNativeTests.swift',
    'Tests/VoxeliaCoreFoundationTests/RenderPresentationPipelineLifetimeTests.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/Probe.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/PipelinePresentationProbe.swift',
    'Tools/plane_presentation_probe.py', 'Tools/presentation_pipeline_probe_check.py'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh', 'Scripts/test.sh',
    'Tools/presentation_pipeline_check.py', 'Tools/Tests/test_presentation_pipeline_check.py'}
SUBSTITUTIONS = [
    ('    observationAttempt: PresentationObservationAttempt = .terminal\n',
     '    observationAttempt: PresentationObservationAttempt = .terminal,\n    scheduled: (@Sendable () async -> Void)? = nil\n'),
    ('    commandBuffer.present(lease.drawable)\n    commandBuffer.commit()\n',
     '    commandBuffer.present(lease.drawable)\n    commandBuffer.commit()\n'
     '    // Release the next initial submission only after this exact buffer committed.\n'
     '    // Failure/cancellation still joins GPU completion and the enclosing frame scope.\n'
     '    await scheduled?()\n')]
SUBSTITUTIONS += [('  ) async throws -> MetalDirectPresentationDecision {\n    try Task.checkCancellation()\n', '  ) async throws -> MetalDirectPresentationDecision {\n    try Task.checkCancellation()\n    // The opt-in overlap is a scalar plane/raster lane; volume history keeps its single owner.\n    guard target.maximumInFlightPresentations == 1 else {\n      throw RenderingContractError.invalidPresentationCapacity\n    }\n'), ('  ) async throws -> MetalResidentDirectPresentationDecision {\n    try Task.checkCancellation()\n', '  ) async throws -> MetalResidentDirectPresentationDecision {\n    try Task.checkCancellation()\n    // The opt-in overlap is a scalar plane/raster lane; volume history keeps its single owner.\n    guard target.maximumInFlightPresentations == 1 else {\n      throw RenderingContractError.invalidPresentationCapacity\n    }\n')]

SUBSTITUTIONS += [('    commandBuffer.present(lease.drawable)\n', '    #if targetEnvironment(simulator)\n      guard lease.minimumPresentationDuration == nil else {\n        throw RenderingContractError.invalidPresentationCapacity\n      }\n      commandBuffer.present(lease.drawable)\n    #else\n      if let minimumDuration = lease.minimumPresentationDuration {\n        commandBuffer.present(lease.drawable,\n          afterMinimumDuration: Double(minimumDuration.nanoseconds) / 1_000_000_000)\n      } else { commandBuffer.present(lease.drawable) }\n    #endif\n'), ('    let opportunity = observationAttempt == .initial\n', '    // A paced two-frame lane can legitimately wait beyond the first host\n    // opportunity. Only its bounded actual callback/property wait may trigger\n    // retry; the legacy early opportunity shortcut remains capacity-one only.\n    let opportunity = observationAttempt == .initial && lease.minimumPresentationDuration == nil\n')]

REQUIRED = {
    PIPELINE: ['guard !commitIsFenced, entries.count < 2',
        'guard activeOperations.count < 2, !activeOperations.contains(ticket) else',
        'activeOperations.insert(ticket)', 'guard activeOperations.remove(ticket) != nil else',
        'if activeOperations.isEmpty, entries.isEmpty, commitWaiter == nil',
        'submissionPermit != nil || retryPermit != nil || (!isPrimed && !entries.isEmpty)',
        'if observation.evidence == .onGlass { isPrimed = true }', 'isPrimed = false',
        'if let lastCommitted, generation <= lastCommitted', 'submissionPermit = permit',
        'guard !failed, submissionPermit == permit else { return }',
        'guard !failed, submissionPermit == nil, retryPermit == nil, entries.last?.permit == permit,',
        'lastCommitted == permit.completion.permit.ticket.generation', 'retryPermit = permit',
        'guard commitWaiter == nil else', 'guard commitWaiter?.permit == permit else { return }',
        'pending?.continuation.resume(throwing: CancellationError())',
        'guard !failed, let index = entries.firstIndex(where: { $0.permit == permit }) else',
        'guard entries[index].completion == nil else', 'abort(RenderingContractError.presentationAlreadyRecorded)',
        'guard observation.presentedInstant.nanoseconds > 0,',
        'observation.evidence == .onGlass || entries.count == 1',
        'let ready = entries.prefix { $0.observation != nil }',
        'if let previous, observation.presentedInstant <= previous',
        'abort(RenderingContractError.nonMonotonicPresentedInstant)',
        'entries.removeFirst(completed.count)', 'if observations.count > capacity { observations.removeFirst() }',
        'entry.completion?.resume(returning: .recorded(observation))',
        'if !commitIsFenced, let pending = commitWaiter',
        'guard entries.contains(where: { $0.permit == permit && $0.completion != nil }) else { return }',
        'failed = true', 'entries.removeAll()', 'submissionPermit = nil', 'retryPermit = nil',
        'commitWaiter = nil', 'for entry in pending { entry.completion?.resume(throwing: error) }',
        'waiting?.continuation.resume(throwing: error)'],
    AUTHORITY: ['maximumInFlightPresentations: Int = 1',
        'try pipeline?.beginOperation(ticket)', 'pipeline?.finishOperation(ticket)', '(1...2).contains(maximumInFlightPresentations)',
        'pipeline = maximumInFlightPresentations == 2 ? RenderPresentationPipeline(capacity: capacity) : nil',
        'if pipeline?.commitIsFenced == true', 'pipeline?.waitForCommitFence(permit, continuation: continuation)',
        'Task { await self.cancelPipelineCommitWait(permit) }', 'Task { await self.cancelPipelineRecord(permit) }',
        'pipeline?.abort(CancellationError())', 'try pipeline?.commit(permit)',
        'guard permit.authorityIdentity == authorityIdentity else',
        'guard permit.surfaceIdentity == surfaceIdentity else',
        'guard permit.completion.permit.ticket.sessionIdentity == sessionIdentity else'],
    TARGET: ['maximumInFlightPresentations: Int = 1', 'guard (1...2).contains(maximumInFlightPresentations)',
        'guard maximumInFlightPresentations == 1 || minimumPresentationDuration != nil else',
        '#if targetEnvironment(simulator)\n      // The simulator SDK provides neither paced presentation nor actual evidence.\n      // Preserve its explicit scheduled capacity-one contract.\n      guard maximumInFlightPresentations == 1 else {\n        throw RenderingContractError.invalidPresentationCapacity\n      }',
        'self.minimumPresentationDuration = maximumInFlightPresentations == 2 ? minimumPresentationDuration : nil',
        'guard outstandingDrawableIDs.isEmpty else',
        'guard outstandingDrawableIDs.count < maximumInFlightPresentations else',
        'guard outstandingDrawableIDs.insert(drawableID).inserted else',
        'guard outstandingDrawableIDs.remove(drawableID) != nil else'],
    FRAME: ['guard target.maximumInFlightPresentations == presentationAuthority.maximumInFlightPresentations else',
        'if presentationAuthority.maximumInFlightPresentations == 2',
        'scheduled = { await presentationAuthority.presentationWasScheduled(presentationPermit) }',
        'try await presentationAuthority.beginPresentationRetry(presentationPermit)',
        'switch try await presentationAuthority.recordPresented(',
        'try? await presentationAuthority.abandonPresentationCommit(committedPermit)', 'await target.invalidate()'],
    SCALAR: ['if presentationAuthority.maximumInFlightPresentations == 1',
        'try await presentationAuthority.beginPresentationOperation(scheduled.ticket)',
        'await presentationAuthority.finishPresentationOperation(scheduled.ticket)',
        'private func executeRetainedScalarRasterPresentationFloat32('],
    SESSION: ['maximumInFlightPresentations: target.maximumInFlightPresentations',
        'await presentationAuthority.invalidatePresentationPipeline()', 'await waitForDrain()']}
TRUE_CLAIMS = ['defaultCapacityOneUnchanged', 'capacityBoundTwo', 'actualPositivePublication',
    'initialSubmissionOrdered', 'retryFenceAtomic', 'terminalWaitersDrained',
    'sourceAndFrameScopesRetained', 'historicalGovernancePreserved', 'coldActualPriming', 'exactIdleOperationScopes']
FALSE_CLAIMS = ['domainMeaning', 'productAdopted', 'qualificationClaim', 'latencyAcceptanceClaim']


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside presentation-pipeline inventory']


def unchanged_executor_errors(before, after):
    for old, new in SUBSTITUTIONS:
        if before.count(old) != 1:
            return ['presentation submission substitution boundary differs']
        before = before.replace(old, new, 1)
    return [] if before == after else [
        'executor differs beyond guarded pacing, initial submission acknowledgement and volume scope refusal']


SCALAR_WRAPPER = '    if presentationAuthority.maximumInFlightPresentations == 1 {\n      return try await executeRetainedScalarRasterPresentationFloat32(\n        scheduled: scheduled, residentField: residentField, residency: residency,\n        maximumSampleCount: maximumSampleCount, executionGate: executionGate,\n        presentationAuthority: presentationAuthority, target: target, ledger: ledger,\n        reservationIdentity: reservationIdentity, evidence: evidence, onGlass: onGlass,\n        residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)\n    }\n    try await presentationAuthority.beginPresentationOperation(scheduled.ticket)\n    let decision: MetalScalarPlaneDirectPresentationDecision\n    do {\n      decision = try await executeRetainedScalarRasterPresentationFloat32(\n        scheduled: scheduled, residentField: residentField, residency: residency,\n        maximumSampleCount: maximumSampleCount, executionGate: executionGate,\n        presentationAuthority: presentationAuthority, target: target, ledger: ledger,\n        reservationIdentity: reservationIdentity, evidence: evidence, onGlass: onGlass,\n        residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)\n    } catch {\n      await presentationAuthority.finishPresentationOperation(scheduled.ticket)\n      throw error\n    }\n    await presentationAuthority.finishPresentationOperation(scheduled.ticket)\n    return decision\n  }\n\n'

def unchanged_scalar_errors(before, after):
    marker = '  public func executeResidentScalarRasterPresentationFloat32('
    start = before.index(marker)
    body = before.index('    try Task.checkCancellation()', start)
    signature = before[start:body]
    private = signature.replace('public func executeResidentScalarRasterPresentationFloat32',
        'private func executeRetainedScalarRasterPresentationFloat32')
    expected = before[:body] + SCALAR_WRAPPER + private + before[body:]
    return [] if after == expected else ['scalar source differs beyond exact bounded-operation wrapper']

def contract_errors(sources):
    errors = []
    for path, source in sources.items():
        if not source.startswith('// SPDX-License-Identifier: MIT'):
            errors.append('source license missing: ' + path)
        for forbidden in ['importVoxeliaMedical', 'importDICOMAdapter', 'fatalError(', 'try!']:
            if forbidden in compact(source): errors.append('domain or safety boundary differs: ' + path)
    for path, tokens in REQUIRED.items():
        errors += ['missing pipeline invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    for key in TRUE_CLAIMS: valid = valid and record.get(key) is True
    for key in FALSE_CLAIMS: valid = valid and record.get(key) is False
    return [] if valid else ['presentation-pipeline claims differ']


def ledger_errors(prior, current):
    items = current.get('items', [])
    valid = (len(items) == len(prior['items']) + 1 and items[:-1] == prior['items']
        and items[-1].get('id') == 'C58-presentation-pipeline'
        and dict(current, items=prior['items']) == prior)
    return [] if valid else ['reuse history differs']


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
        return errors + ['required regular file missing']
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += contract_errors({path: (root / path).read_text() for path in REQUIRED})
    errors += unchanged_executor_errors(git('show', BASE + ':' + EXECUTOR), (root / EXECUTOR).read_text())
    errors += unchanged_scalar_errors(git('show', BASE + ':' + SCALAR), (root / SCALAR).read_text())
    errors += ledger_errors(json.loads(git('show', BASE + ':' + LEDGER)),
        json.loads((root / LEDGER).read_text()))
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('presentation_callback_check',
            'presentation_pipeline_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    expected_test = git('show', BASE + ':Scripts/test.sh').replace(
        '    "MetalScalarRasterPresentationTests.physicalRasterPresentation"',
        '    "MetalScalarRasterPresentationTests.physicalRasterPresentation"\n'
        '    "RenderPresentationPipelineNativeTests.physicalPipeline"')
    expected_test = expected_test.replace(
        '    "D87MetalResidentReleaseLifetimeTests.inactiveErrorEscapesChildTask"',
        '    "D87MetalResidentReleaseLifetimeTests.inactiveErrorEscapesChildTask"\n'
        '    "RenderPresentationPipelineLifetimeTests.cancelAndCloseBoth"')
    if (root / 'Scripts/test.sh').read_text() != expected_test:
        errors.append('owner test isolation or lifetime routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-pipeline-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            for args in [('clone', '--quiet', '--shared', '--dissociate', '--no-checkout', str(root), str(clone)),
                         ('-C', str(clone), 'checkout', '--quiet', '--detach', BASE)]:
                if command(root, 'git', *args).returncode:
                    return errors + ['reference clone/checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr, flush=True)
                    errors.append('reference failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-presentation-pipeline', 'errors': errors}))
    sys.exit(bool(errors))
