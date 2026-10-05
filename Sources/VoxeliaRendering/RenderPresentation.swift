// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaExecution

public struct RenderPresentationAuthorityIdentity: Hashable, Sendable {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-authority.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }
}

public struct RenderPresentationSurfaceIdentity: Hashable, Sendable {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-surface.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }
}

public struct RenderPresentedInstant: Hashable, Comparable, Sendable {
    public let nanoseconds: UInt64

    public init(nanoseconds: UInt64) {
        self.nanoseconds = nanoseconds
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }
}

public enum RenderPresentationSuppressionReason: Hashable, Sendable {
    case belowFloor(generation: ExecutionGeneration, floor: ExecutionGeneration)
    case superseded(generation: ExecutionGeneration, newest: ExecutionGeneration)
}

public struct RenderPresentationPermit: Hashable, Sendable {
    public let authorityIdentity: RenderPresentationAuthorityIdentity
    public let surfaceIdentity: RenderPresentationSurfaceIdentity
    public let completion: CompletedRenderExecution
    public let contentIdentity: VoxeliaDigest

    fileprivate init(
        authorityIdentity: RenderPresentationAuthorityIdentity,
        surfaceIdentity: RenderPresentationSurfaceIdentity,
        completion: CompletedRenderExecution
    ) throws {
        self.authorityIdentity = authorityIdentity
        self.surfaceIdentity = surfaceIdentity
        self.completion = completion
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-permit.v1")
        )
        encoder.append(authorityIdentity.digest)
        encoder.append(surfaceIdentity.digest)
        encoder.append(completion.permit.contentIdentity)
        encoder.append(completion.result.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}

public enum RenderPresentationAdmissionDecision: Hashable, Sendable {
    case admitted(RenderPresentationPermit)
    case suppressed(RenderPresentationSuppressionReason)
}

public enum RenderPresentationCommitDecision: Hashable, Sendable {
    case committed(RenderPresentationPermit)
    case suppressed(RenderPresentationSuppressionReason)
}

/// What a presented observation's instant attests.
/// How one presented frame treats the session's presentation history.
/// `blend`, the historical behaviour, applies the commitment's history weight
/// (attenuated by camera motion when a motion scale is committed).
/// `replace` presents the frame without any share of the history and writes
/// it as the new history, so a frame at a final pose carries no lag from the
/// poses before it.
public enum RenderPresentationHistoryDirective: String, Hashable, Sendable {
    case blend
    case replace
}

public enum RenderPresentationEvidence: String, Hashable, Sendable {
    /// The drawable's on-glass timestamp was observed before the frame
    /// returned. A host clock or visible window cannot supply this evidence.
    case onGlass
    /// The frame returned once its completed command buffer had handed the
    /// drawable to the compositor; the instant is the scheduling instant and
    /// a separate on-glass instant may arrive afterwards if the drawable is
    /// displayed. Scheduled evidence alone does not establish display success.
    case scheduled
}

public struct RenderPresentedObservation: Hashable, Sendable {
    public let authorityIdentity: RenderPresentationAuthorityIdentity
    public let surfaceIdentity: RenderPresentationSurfaceIdentity
    public let sessionIdentity: ExecutionSessionIdentity
    public let generation: ExecutionGeneration
    public let presentedInstant: RenderPresentedInstant
    public let evidence: RenderPresentationEvidence
    public let renderResultIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest

    fileprivate init(
        permit: RenderPresentationPermit,
        presentedInstant: RenderPresentedInstant,
        evidence: RenderPresentationEvidence
    ) throws {
        authorityIdentity = permit.authorityIdentity
        surfaceIdentity = permit.surfaceIdentity
        sessionIdentity = permit.completion.permit.ticket.sessionIdentity
        generation = permit.completion.permit.ticket.generation
        self.presentedInstant = presentedInstant
        self.evidence = evidence
        renderResultIdentity = permit.completion.result.contentIdentity
        // On-glass observations keep their historical identity byte-for-byte;
        // scheduled evidence is identity-bearing under a successor domain.
        let domain = evidence == .onGlass
            ? "voxelia.rendering.presented-observation.v1"
            : "voxelia.rendering.presented-observation.v2"
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(domain)
        )
        encoder.append(permit.contentIdentity)
        encoder.append(presentedInstant.nanoseconds)
        if evidence != .onGlass {
            encoder.append(evidence.rawValue)
        }
        contentIdentity = encoder.finalize()
    }
}

public enum RenderPresentationRecordDecision: Hashable, Sendable {
    case recorded(RenderPresentedObservation)
    case suppressed(RenderPresentationSuppressionReason)
}

public struct RenderPresentationSnapshot: Hashable, Sendable {
    public let authorityIdentity: RenderPresentationAuthorityIdentity
    public let surfaceIdentity: RenderPresentationSurfaceIdentity
    public let sessionIdentity: ExecutionSessionIdentity
    public let capacity: Int
    public let presentationFloor: ExecutionGeneration?
    public let newestAdmittedGeneration: ExecutionGeneration?
    public let committedGeneration: ExecutionGeneration?
    public let retainedObservations: [RenderPresentedObservation]
    public let recordedTotal: UInt64
}

/// Single bounded authority for one live presentation surface.
public actor RenderPresentationAuthority {
    public nonisolated let authorityIdentity: RenderPresentationAuthorityIdentity
    public nonisolated let surfaceIdentity: RenderPresentationSurfaceIdentity
    public nonisolated let sessionIdentity: ExecutionSessionIdentity
    public nonisolated let capacity: Int

    package nonisolated let maximumInFlightPresentations: Int
    private var pipeline: RenderPresentationPipeline?
    private var floor: ExecutionGeneration?
    private var newestPermit: RenderPresentationPermit?
    private var committedPermit: RenderPresentationPermit?
    private var recordedPermitIdentity: VoxeliaDigest?
    private var observations: [RenderPresentedObservation] = []
    private var recordedTotal: UInt64 = 0

    /// Two in-flight operations opt into ordered committed publication. Each
    /// operation must commit before recording; only actual positive observations
    /// can overlap. Metal sessions derive this immutable bound from their target.
    public init(
        authorityIdentity: RenderPresentationAuthorityIdentity,
        surfaceIdentity: RenderPresentationSurfaceIdentity,
        sessionIdentity: ExecutionSessionIdentity,
        capacity: Int,
        maximumInFlightPresentations: Int = 1
    ) throws {
        guard (2...4_096).contains(capacity), (1...2).contains(maximumInFlightPresentations) else {
            throw RenderingContractError.invalidPresentationCapacity
        }
        self.authorityIdentity = authorityIdentity
        self.surfaceIdentity = surfaceIdentity
        self.sessionIdentity = sessionIdentity
        self.capacity = capacity
        self.maximumInFlightPresentations = maximumInFlightPresentations
        pipeline = maximumInFlightPresentations == 2 ? RenderPresentationPipeline(capacity: capacity) : nil
    }

    public func raiseFloor(to generation: ExecutionGeneration) {
        if let current = floor {
            if generation > current { floor = generation }
        } else {
            floor = generation
        }
    }

    public func admit(
        _ completion: CompletedRenderExecution,
        on surfaceIdentity: RenderPresentationSurfaceIdentity
    ) throws -> RenderPresentationAdmissionDecision {
        guard pipeline?.failed != true else { throw RenderingContractError.presentationCommitMismatch }
        guard surfaceIdentity == self.surfaceIdentity else {
            throw RenderingContractError.presentationSurfaceMismatch
        }
        let ticket = completion.permit.ticket
        guard ticket.sessionIdentity == sessionIdentity else {
            throw RenderingContractError.presentationSessionMismatch
        }
        switch completion.result.output {
        case .presentationCompleted, .presentationAndReadback:
            break
        case .offscreenReadback:
            throw RenderingContractError.presentationOutputIntentMismatch
        }
        if let floor, ticket.generation <= floor {
            return .suppressed(.belowFloor(generation: ticket.generation, floor: floor))
        }
        if let newest = newestPermit?.completion.permit.ticket.generation,
           ticket.generation <= newest {
            return .suppressed(.superseded(generation: ticket.generation, newest: newest))
        }
        let permit = try RenderPresentationPermit(
            authorityIdentity: authorityIdentity,
            surfaceIdentity: surfaceIdentity,
            completion: completion
        )
        newestPermit = permit
        recordedPermitIdentity = nil
        return .admitted(permit)
    }

    public func recordPresented(
        _ permit: RenderPresentationPermit,
        at instant: RenderPresentedInstant,
        evidence: RenderPresentationEvidence = .onGlass
    ) async throws -> RenderPresentationRecordDecision {
        guard permit.authorityIdentity == authorityIdentity else {
            throw RenderingContractError.presentationAuthorityMismatch
        }
        guard permit.surfaceIdentity == surfaceIdentity else {
            throw RenderingContractError.presentationSurfaceMismatch
        }
        guard permit.completion.permit.ticket.sessionIdentity == sessionIdentity else {
            throw RenderingContractError.presentationSessionMismatch
        }
        if pipeline != nil {
            let observation = try RenderPresentedObservation(permit: permit, presentedInstant: instant, evidence: evidence)
            try Task.checkCancellation()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pipeline?.record(observation, permit: permit, continuation: continuation)
                }
            } onCancel: {
                Task { await self.cancelPipelineRecord(permit) }
            }
        }
        guard let newestPermit else {
            throw RenderingContractError.presentationPermitMismatch
        }
        let generation = permit.completion.permit.ticket.generation
        let wasCommitted = committedPermit == permit
        if !wasCommitted {
            let newest = newestPermit.completion.permit.ticket.generation
            if let floor, generation <= floor {
                return .suppressed(.belowFloor(generation: generation, floor: floor))
            }
            guard permit == newestPermit else {
                return .suppressed(.superseded(generation: generation, newest: newest))
            }
        }
        guard recordedPermitIdentity != permit.contentIdentity else {
            throw RenderingContractError.presentationAlreadyRecorded
        }
        if let last = observations.last?.presentedInstant, instant <= last {
            throw RenderingContractError.nonMonotonicPresentedInstant
        }
        let observation = try RenderPresentedObservation(
            permit: permit,
            presentedInstant: instant,
            evidence: evidence
        )
        recordedPermitIdentity = permit.contentIdentity
        if wasCommitted { committedPermit = nil }
        if recordedTotal < UInt64.max { recordedTotal += 1 }
        observations.append(observation)
        if observations.count > capacity { observations.removeFirst() }
        return .recorded(observation)
    }

    /// Atomically commits the newest admitted permit to physical scheduling.
    /// Once committed, its actual callback is recorded even if a newer
    /// generation is admitted while the display system holds the drawable.
    public func commitForPresentation(
        _ permit: RenderPresentationPermit
    ) async throws -> RenderPresentationCommitDecision {
        guard permit.authorityIdentity == authorityIdentity else {
            throw RenderingContractError.presentationAuthorityMismatch
        }
        guard permit.surfaceIdentity == surfaceIdentity else {
            throw RenderingContractError.presentationSurfaceMismatch
        }
        guard permit.completion.permit.ticket.sessionIdentity == sessionIdentity else {
            throw RenderingContractError.presentationSessionMismatch
        }
        if pipeline != nil {
            try Task.checkCancellation()
            if pipeline?.commitIsFenced == true {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        pipeline?.waitForCommitFence(permit, continuation: continuation)
                    }
                } onCancel: {
                    Task { await self.cancelPipelineCommitWait(permit) }
                }
                try Task.checkCancellation()
            }
            guard pipeline?.failed != true else { throw RenderingContractError.presentationCommitMismatch }
        }
        guard let newestPermit else {
            throw RenderingContractError.presentationPermitMismatch
        }
        let generation = permit.completion.permit.ticket.generation
        let newest = newestPermit.completion.permit.ticket.generation
        if let floor, generation <= floor {
            return .suppressed(.belowFloor(generation: generation, floor: floor))
        }
        guard permit == newestPermit else {
            return .suppressed(.superseded(generation: generation, newest: newest))
        }
        if pipeline != nil {
            try pipeline?.commit(permit)
            return .committed(permit)
        }
        guard committedPermit == nil else {
            throw RenderingContractError.presentationAlreadyCommitted
        }
        guard recordedPermitIdentity != permit.contentIdentity else {
            throw RenderingContractError.presentationAlreadyRecorded
        }
        committedPermit = permit
        return .committed(permit)
    }

    /// Clears a physical scheduling commit after a backend failure before an
    /// actual presented callback. A foreign or stale permit cannot clear it.
    public func abandonPresentationCommit(_ permit: RenderPresentationPermit) throws {
        if pipeline != nil { try pipeline?.abandon(permit); return }
        guard committedPermit == permit else {
            throw RenderingContractError.presentationCommitMismatch
        }
        committedPermit = nil
    }

    /// Retains exact scalar work before preparation. Ending the scope is awaited
    /// after source/mask/frame cleanup, including cancellation and early refusal.
    package func beginPresentationOperation(_ ticket: ExecutionTicket) throws {
        guard pipeline != nil else { return }
        try Task.checkCancellation()
        guard ticket.sessionIdentity == sessionIdentity else {
            throw RenderingContractError.presentationSessionMismatch
        }
        try pipeline?.beginOperation(ticket)
    }

    package func finishPresentationOperation(_ ticket: ExecutionTicket) {
        pipeline?.finishOperation(ticket)
    }

    /// Acknowledges the exact initial command-buffer commit. It releases the
    /// next physical submission only once primed; cold work still awaits actual
    /// evidence. Observation and resource ownership stay live.
    package func presentationWasScheduled(_ permit: RenderPresentationPermit) {
        pipeline?.scheduled(permit)
    }

    /// The retry fence is atomic with newer physical-commit admission. A
    /// capacity-one owner keeps its historical one-fresh-drawable retry path.
    package func beginPresentationRetry(_ permit: RenderPresentationPermit) throws {
        if pipeline != nil { try pipeline?.beginRetry(permit) }
    }

    package func invalidatePresentationPipeline() {
        pipeline?.abort(CancellationError())
    }

    private func cancelPipelineRecord(_ permit: RenderPresentationPermit) {
        pipeline?.cancelRecord(permit)
    }

    private func cancelPipelineCommitWait(_ permit: RenderPresentationPermit) {
        pipeline?.cancelCommitWait(permit)
    }

    package func presentationPipelineState() -> RenderPresentationPipelineState {
        .init(committedGenerations: pipeline?.entries.map { $0.permit.completion.permit.ticket.generation } ?? [],
              submissionGeneration: pipeline?.submissionPermit?.completion.permit.ticket.generation,
              retryGeneration: pipeline?.retryPermit?.completion.permit.ticket.generation,
              commitWaiterCount: pipeline?.commitWaiter == nil ? 0 : 1,
              pendingObservationCount: pipeline?.entries.filter { $0.observation != nil }.count ?? 0,
              failed: pipeline?.failed ?? false,
              activeOperationCount: pipeline?.activeOperations.count ?? 0,
              isPrimed: pipeline?.isPrimed ?? false)
    }

    public func snapshot() -> RenderPresentationSnapshot {
        RenderPresentationSnapshot(
            authorityIdentity: authorityIdentity,
            surfaceIdentity: surfaceIdentity,
            sessionIdentity: sessionIdentity,
            capacity: capacity,
            presentationFloor: floor,
            newestAdmittedGeneration: newestPermit?.completion.permit.ticket.generation,
            committedGeneration: pipeline?.entries.first?.permit.completion.permit.ticket.generation
                ?? committedPermit?.completion.permit.ticket.generation,
            retainedObservations: pipeline?.observations ?? observations,
            recordedTotal: pipeline?.recordedTotal ?? recordedTotal
        )
    }
}

/// Exact descriptive statistics over actual presented callbacks. This value
/// intentionally contains no pass/fail verdict; Validation owns verdicts.
public struct RenderCadenceObservation: Hashable, Sendable {
    public static let minimumPresentedFrameCount = 17

    public let surfaceIdentity: RenderPresentationSurfaceIdentity
    public let sessionIdentity: ExecutionSessionIdentity
    public let presentedFrameCount: Int
    public let intervalCount: Int
    public let medianIntervalNanoseconds: UInt64
    public let p95IntervalNanoseconds: UInt64
    public let maximumIntervalNanoseconds: UInt64
    public let refreshMultipleHistogram: [UInt64: UInt64]
    public let modalRefreshMultiple: UInt64
    public let modalIntervalCount: UInt64
    public let differingTransitionCount: UInt64
    public let transitionCount: UInt64

    public static func analyze(
        _ observations: [RenderPresentedObservation],
        refreshPeriod: RenderPolicyDuration
    ) throws -> RenderCadenceObservation {
        guard observations.count >= minimumPresentedFrameCount else {
            throw RenderingContractError.insufficientPresentedObservations(
                required: minimumPresentedFrameCount,
                observed: observations.count
            )
        }
        let first = observations[0]
        guard observations.allSatisfy({
            $0.surfaceIdentity == first.surfaceIdentity
                && $0.sessionIdentity == first.sessionIdentity
        }) else {
            throw RenderingContractError.mixedPresentationObservationRun
        }
        var intervals: [UInt64] = []
        var multiples: [UInt64] = []
        var histogram: [UInt64: UInt64] = [:]
        intervals.reserveCapacity(observations.count - 1)
        multiples.reserveCapacity(observations.count - 1)
        for index in 1..<observations.count {
            let current = observations[index].presentedInstant.nanoseconds
            let previous = observations[index - 1].presentedInstant.nanoseconds
            guard current > previous else {
                throw RenderingContractError.nonMonotonicPresentedInstant
            }
            let interval = current - previous
            intervals.append(interval)
            let quotient = interval / refreshPeriod.nanoseconds
            let remainder = interval % refreshPeriod.nanoseconds
            let threshold = refreshPeriod.nanoseconds / 2
                + refreshPeriod.nanoseconds % 2
            let rounded = remainder >= threshold ? quotient + 1 : quotient
            let multiple = max(1, rounded)
            multiples.append(multiple)
            let count = histogram[multiple, default: 0]
            histogram[multiple] = count < UInt64.max ? count + 1 : count
        }
        guard let modal = histogram.keys.min(by: { left, right in
            let leftCount = histogram[left, default: 0]
            let rightCount = histogram[right, default: 0]
            return leftCount == rightCount ? left < right : leftCount > rightCount
        }) else {
            throw RenderingContractError.insufficientPresentedObservations(
                required: minimumPresentedFrameCount,
                observed: observations.count
            )
        }
        let sorted = intervals.sorted()
        let median: UInt64
        if sorted.count.isMultiple(of: 2) {
            let left = sorted[sorted.count / 2 - 1]
            let right = sorted[sorted.count / 2]
            median = left / 2 + right / 2 + (left % 2 + right % 2) / 2
        } else {
            median = sorted[sorted.count / 2]
        }
        let p95Rank = sorted.count / 100 * 95
            + (sorted.count % 100 * 95 + 99) / 100
        let p95Index = p95Rank - 1
        let transitions = multiples.count - 1
        let differing = zip(multiples, multiples.dropFirst()).reduce(UInt64(0)) {
            let increment: UInt64 = $1.0 == $1.1 ? 0 : 1
            return $0 < UInt64.max ? $0 + increment : $0
        }
        return RenderCadenceObservation(
            surfaceIdentity: first.surfaceIdentity,
            sessionIdentity: first.sessionIdentity,
            presentedFrameCount: observations.count,
            intervalCount: intervals.count,
            medianIntervalNanoseconds: median,
            p95IntervalNanoseconds: sorted[p95Index],
            maximumIntervalNanoseconds: sorted[sorted.count - 1],
            refreshMultipleHistogram: histogram,
            modalRefreshMultiple: modal,
            modalIntervalCount: histogram[modal, default: 0],
            differingTransitionCount: differing,
            transitionCount: UInt64(transitions)
        )
    }
}
