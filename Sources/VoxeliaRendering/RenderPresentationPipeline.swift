// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaExecution

/// Actor-confined state for the opt-in two-commit presentation lane. Every
/// continuation is bounded by an exact committed permit or the sole retry fence.
struct RenderPresentationPipeline {
    struct Entry {
        let permit: RenderPresentationPermit
        var observation: RenderPresentedObservation?
        var completion: CheckedContinuation<RenderPresentationRecordDecision, any Error>?
    }
    struct CommitWaiter {
        let permit: RenderPresentationPermit
        let continuation: CheckedContinuation<Void, any Error>
    }
    let capacity: Int
    var entries: [Entry] = []
    var observations: [RenderPresentedObservation] = []
    var recordedTotal: UInt64 = 0
    var lastCommitted: ExecutionGeneration?
    var submissionPermit: RenderPresentationPermit?
    var retryPermit: RenderPresentationPermit?
    var commitWaiter: CommitWaiter?
    var failed = false
    var activeOperations: Set<ExecutionTicket> = []
    var isPrimed = false

    mutating func beginOperation(_ ticket: ExecutionTicket) throws {
        guard !failed else { throw RenderingContractError.presentationCommitMismatch }
        guard activeOperations.count < 2, !activeOperations.contains(ticket) else {
            throw RenderingContractError.presentationAlreadyCommitted
        }
        resetPrimingIfIdle()
        activeOperations.insert(ticket)
    }

    mutating func finishOperation(_ ticket: ExecutionTicket) {
        guard activeOperations.remove(ticket) != nil else {
            abort(RenderingContractError.presentationCommitMismatch); return
        }
        resetPrimingIfIdle()
    }

    private mutating func resetPrimingIfIdle() {
        // A successor may still be preparing or awaiting its commit fence when
        // the positive prefix becomes empty. Only genuinely drained work is idle.
        if activeOperations.isEmpty, entries.isEmpty, commitWaiter == nil {
            isPrimed = false
        }
    }

    mutating func commit(_ permit: RenderPresentationPermit) throws {
        guard !failed else { throw RenderingContractError.presentationCommitMismatch }
        guard !commitIsFenced, entries.count < 2 else {
            throw RenderingContractError.presentationAlreadyCommitted
        }
        let generation = permit.completion.permit.ticket.generation
        if let lastCommitted, generation <= lastCommitted {
            throw RenderingContractError.presentationAlreadyCommitted
        }
        entries.append(Entry(permit: permit))
        lastCommitted = generation
        submissionPermit = permit
    }

    mutating func scheduled(_ permit: RenderPresentationPermit) {
        guard !failed, submissionPermit == permit else { return }
        submissionPermit = nil
        resumeCommitWaiterIfReady()
    }

    var commitIsFenced: Bool {
        // Cold or resumed work must publish its first actual positive before a
        // second physical commit. Scheduled acknowledgements cannot prime a burst.
        submissionPermit != nil || retryPermit != nil || (!isPrimed && !entries.isEmpty)
    }

    mutating func beginRetry(_ permit: RenderPresentationPermit) throws {
        guard !failed, submissionPermit == nil, retryPermit == nil, entries.last?.permit == permit,
              lastCommitted == permit.completion.permit.ticket.generation else {
            throw RenderingContractError.presentationCommitMismatch
        }
        // Reserving this fence and admitting a newer commit happen in the same
        // authority actor. The fence remains owned until this retry terminates.
        retryPermit = permit
    }

    mutating func waitForCommitFence(_ permit: RenderPresentationPermit,
                              continuation: CheckedContinuation<Void, any Error>) {
        guard !failed else {
            continuation.resume(throwing: RenderingContractError.presentationCommitMismatch); return
        }
        guard commitIsFenced else { continuation.resume(); return }
        guard commitWaiter == nil else {
            continuation.resume(throwing: RenderingContractError.presentationAlreadyCommitted); return
        }
        commitWaiter = CommitWaiter(permit: permit, continuation: continuation)
    }

    mutating func cancelCommitWait(_ permit: RenderPresentationPermit) {
        guard commitWaiter?.permit == permit else { return }
        let pending = commitWaiter
        commitWaiter = nil
        pending?.continuation.resume(throwing: CancellationError())
        resetPrimingIfIdle()
    }

    mutating func record(_ observation: RenderPresentedObservation, permit: RenderPresentationPermit,
                        continuation: CheckedContinuation<RenderPresentationRecordDecision, any Error>) {
        guard !failed, let index = entries.firstIndex(where: { $0.permit == permit }) else {
            continuation.resume(throwing: RenderingContractError.presentationCommitMismatch); return
        }
        guard entries[index].completion == nil else {
            abort(RenderingContractError.presentationAlreadyRecorded)
            continuation.resume(throwing: RenderingContractError.presentationAlreadyRecorded); return
        }
        guard observation.presentedInstant.nanoseconds > 0,
              observation.evidence == .onGlass || entries.count == 1 else {
            abort(RenderingContractError.nonMonotonicPresentedInstant)
            continuation.resume(throwing: RenderingContractError.nonMonotonicPresentedInstant); return
        }
        // A public caller supplying an actual observation also proves that its
        // initial submission occurred, even without the internal early ack.
        if submissionPermit == permit { submissionPermit = nil }
        entries[index].observation = observation
        entries[index].completion = continuation
        flushPositivePrefix()
    }

    private mutating func flushPositivePrefix() {
        let ready = entries.prefix { $0.observation != nil }
        var previous = observations.last?.presentedInstant
        for entry in ready {
            guard let observation = entry.observation else { return }
            if let previous, observation.presentedInstant <= previous {
                abort(RenderingContractError.nonMonotonicPresentedInstant); return
            }
            previous = observation.presentedInstant
        }
        let completed = Array(ready)
        entries.removeFirst(completed.count)
        for entry in completed {
            guard let observation = entry.observation else { continue }
            observations.append(observation)
            if observation.evidence == .onGlass { isPrimed = true }
            if observations.count > capacity { observations.removeFirst() }
            if recordedTotal < UInt64.max { recordedTotal += 1 }
            if retryPermit == entry.permit { retryPermit = nil }
            entry.completion?.resume(returning: .recorded(observation))
        }
        resetPrimingIfIdle()
        resumeCommitWaiterIfReady()
    }

    private mutating func resumeCommitWaiterIfReady() {
        if !commitIsFenced, let pending = commitWaiter {
            commitWaiter = nil
            pending.continuation.resume()
        }
    }

    mutating func cancelRecord(_ permit: RenderPresentationPermit) {
        guard entries.contains(where: { $0.permit == permit && $0.completion != nil }) else { return }
        abort(CancellationError())
    }

    mutating func abandon(_ permit: RenderPresentationPermit) throws {
        guard entries.contains(where: { $0.permit == permit }) else {
            throw RenderingContractError.presentationCommitMismatch
        }
        abort(RenderingContractError.presentationCommitMismatch)
    }

    mutating func abort(_ error: any Error) {
        failed = true
        isPrimed = false
        let pending = entries
        let waiting = commitWaiter
        entries.removeAll()
        submissionPermit = nil
        retryPermit = nil
        commitWaiter = nil
        for entry in pending { entry.completion?.resume(throwing: error) }
        waiting?.continuation.resume(throwing: error)
    }
}

package struct RenderPresentationPipelineState: Sendable {
    package let committedGenerations: [ExecutionGeneration]
    package let submissionGeneration: ExecutionGeneration?
    package let retryGeneration: ExecutionGeneration?
    package let commitWaiterCount: Int
    package let pendingObservationCount: Int
    package let failed: Bool
    package let activeOperationCount: Int
    package let isPrimed: Bool
}
