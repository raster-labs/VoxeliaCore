// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

/// A positive, exact duration used as render-policy evidence.
public struct RenderPolicyDuration: Hashable, Comparable, Sendable {
    public let nanoseconds: UInt64

    public init(nanoseconds: UInt64) throws {
        guard nanoseconds > 0 else {
            throw RenderingContractError.invalidPolicyDuration
        }
        self.nanoseconds = nanoseconds
    }

    fileprivate init(knownPositiveNanoseconds: UInt64) {
        nanoseconds = knownPositiveNanoseconds
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }
}

public enum RenderPolicyMode: String, Hashable, Sendable {
    case interactive
    case settled
}

/// Damped timing evidence with deliberately separate mode histories.
public struct ModeSeparatedRenderEstimator: Hashable, Sendable {
    public private(set) var interactive: RenderPolicyDuration?
    public private(set) var settled: RenderPolicyDuration?

    public init() {}

    public mutating func recordInteractive(_ duration: RenderPolicyDuration) {
        interactive = Self.midpoint(previous: interactive, observation: duration)
    }

    public mutating func recordSettled(_ duration: RenderPolicyDuration) {
        settled = Self.midpoint(previous: settled, observation: duration)
    }

    public func estimate(for mode: RenderPolicyMode) -> RenderPolicyDuration? {
        switch mode {
        case .interactive: interactive
        case .settled: settled
        }
    }

    private static func midpoint(
        previous: RenderPolicyDuration?,
        observation: RenderPolicyDuration
    ) -> RenderPolicyDuration {
        guard let previous else { return observation }
        let left = previous.nanoseconds
        let right = observation.nanoseconds
        let mean = left / 2 + right / 2 + (left % 2 + right % 2) / 2
        return RenderPolicyDuration(knownPositiveNanoseconds: mean)
    }
}

public struct RenderPolicyInteractionIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.policy-interaction.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

/// Ordered quality offers and the evidence required to move between them.
public struct RenderPolicyConfiguration: Hashable, Sendable {
    public let qualityRungs: [RenderQualityCommitment]
    /// Optional quality reserved for non-interactive presentations. When it is
    /// absent, settled frames retain the original adaptive-rung behavior.
    public let settledQuality: RenderQualityCommitment?
    public let interactiveBudget: RenderPolicyDuration
    public let settledBudget: RenderPolicyDuration
    public let promotionEvidenceCount: UInt64
    public let initialRungIndex: Int
    /// Evidence an interactive frame returns with. `onGlass`, the historical
    /// value, waits for the drawable's on-glass timestamp; `scheduled`
    /// returns once the drawable is handed to the compositor so the next
    /// frame's work overlaps this frame's on-glass wait. Settled frames
    /// always return with on-glass evidence.
    public let interactivePresentationEvidence: RenderPresentationEvidence
    public let contentIdentity: VoxeliaDigest

    /// A higher rung never marches fewer rays than a lower one: an absent
    /// ray raster is the full presented viewport and therefore never below a
    /// committed raster, while a committed raster never sits above an
    /// absent one.
    static func rayRasterOrdered(
        lower: RenderQualityCommitment,
        higher: RenderQualityCommitment
    ) -> Bool {
        switch (lower.presentationRayRaster, higher.presentationRayRaster) {
        case (nil, nil), (.some, nil): true
        case (nil, .some): false
        case (.some(let low), .some(let high)):
            high.pixelCount >= low.pixelCount
        }
    }

    public init(
        qualityRungs: [RenderQualityCommitment],
        settledQuality: RenderQualityCommitment? = nil,
        interactiveBudget: RenderPolicyDuration,
        settledBudget: RenderPolicyDuration,
        promotionEvidenceCount: UInt64,
        initialRungIndex: Int,
        interactivePresentationEvidence: RenderPresentationEvidence = .onGlass
    ) throws {
        guard !qualityRungs.isEmpty,
              promotionEvidenceCount > 0,
              qualityRungs.indices.contains(initialRungIndex) else {
            throw RenderingContractError.invalidPolicyConfiguration
        }
        for index in qualityRungs.indices.dropFirst() {
            let lower = qualityRungs[index - 1]
            let higher = qualityRungs[index]
            guard higher.sampleStepLength <= lower.sampleStepLength,
                  higher.referenceSampleLength == lower.referenceSampleLength,
                  higher.maximumPixelCount >= lower.maximumPixelCount,
                  higher.maximumSamplesPerRay >= lower.maximumSamplesPerRay,
                  higher.maximumTotalSamples > lower.maximumTotalSamples,
                  higher.presentationReconstructionRadius
                      <= lower.presentationReconstructionRadius,
                  higher.presentationHistoryWeight
                      <= lower.presentationHistoryWeight,
                  !higher.usesCubicBSplineReconstruction
                      || lower.usesCubicBSplineReconstruction,
                  !higher.usesEdgePreservingReconstruction
                      || lower.usesEdgePreservingReconstruction,
                  Self.rayRasterOrdered(lower: lower, higher: higher) else {
                throw RenderingContractError.invalidPolicyRungOrder(index: index)
            }
        }
        self.qualityRungs = qualityRungs
        self.settledQuality = settledQuality
        self.interactiveBudget = interactiveBudget
        self.settledBudget = settledBudget
        self.promotionEvidenceCount = promotionEvidenceCount
        self.initialRungIndex = initialRungIndex
        self.interactivePresentationEvidence = interactivePresentationEvidence
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.policy-configuration.v1")
        )
        encoder.append(UInt64(qualityRungs.count))
        for rung in qualityRungs { encoder.append(rung.contentIdentity) }
        encoder.append(interactiveBudget.nanoseconds)
        encoder.append(settledBudget.nanoseconds)
        encoder.append(promotionEvidenceCount)
        encoder.append(UInt64(initialRungIndex))
        if let settledQuality {
            encoder.append("settled-quality")
            encoder.append(settledQuality.contentIdentity)
        }
        // Historical configurations keep their identity; scheduled interactive
        // evidence is identity-bearing only when committed.
        if interactivePresentationEvidence != .onGlass {
            encoder.append("interactive-presentation-evidence")
            encoder.append(interactivePresentationEvidence.rawValue)
        }
        contentIdentity = encoder.finalize()
    }
}

/// One immutable revision of the active interaction's frozen policy contract.
public struct RenderPolicyCommitment: Hashable, Sendable {
    public let interactionIdentity: RenderPolicyInteractionIdentity
    public let revision: UInt64
    public let rungIndex: Int
    public let quality: RenderQualityCommitment
    public let frozenBudget: RenderPolicyDuration
    public let contentIdentity: VoxeliaDigest

    fileprivate init(
        interactionIdentity: RenderPolicyInteractionIdentity,
        revision: UInt64,
        rungIndex: Int,
        quality: RenderQualityCommitment,
        frozenBudget: RenderPolicyDuration
    ) throws {
        self.interactionIdentity = interactionIdentity
        self.revision = revision
        self.rungIndex = rungIndex
        self.quality = quality
        self.frozenBudget = frozenBudget
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.policy-commitment.v1")
        )
        encoder.append(interactionIdentity.digest)
        encoder.append(revision)
        encoder.append(UInt64(rungIndex))
        encoder.append(quality.contentIdentity)
        encoder.append(frozenBudget.nanoseconds)
        contentIdentity = encoder.finalize()
    }
}

public enum RenderPolicyObservationDecision: Hashable, Sendable {
    case retained(RenderPolicyCommitment)
    case demoted(RenderPolicyCommitment)
    case floorReached(RenderPolicyCommitment)
}

public enum RenderPolicyConclusionDisposition: String, Hashable, Sendable {
    case noEvidence
    case retained
    case demotionPersisted
    case promoted
}

public enum RenderPolicySettledObservationDecision: String, Hashable, Sendable {
    case withinBudget
    case overBudget
}

public struct RenderPolicyConclusion: Hashable, Sendable {
    public let endedCommitment: RenderPolicyCommitment
    public let nextRungIndex: Int
    public let disposition: RenderPolicyConclusionDisposition
    public let interactiveEstimate: RenderPolicyDuration?
}

public struct RenderPolicySnapshot: Hashable, Sendable {
    public let configurationIdentity: VoxeliaDigest
    public let nextRungIndex: Int
    public let activeCommitment: RenderPolicyCommitment?
    public let estimator: ModeSeparatedRenderEstimator
}

/// The sole renderer-neutral owner of quality movement and timing evidence.
public struct RenderPolicy: Sendable {
    public let configuration: RenderPolicyConfiguration
    public private(set) var estimator = ModeSeparatedRenderEstimator()

    private var nextRungIndex: Int
    private var active: ActiveInteraction?

    public init(configuration: RenderPolicyConfiguration) {
        self.configuration = configuration
        nextRungIndex = configuration.initialRungIndex
    }

    public mutating func beginInteraction(
        _ identity: RenderPolicyInteractionIdentity
    ) throws -> RenderPolicyCommitment {
        guard active == nil else {
            throw RenderingContractError.policyInteractionAlreadyActive
        }
        let commitment = try makeCommitment(
            identity: identity,
            revision: 1,
            rungIndex: nextRungIndex
        )
        active = ActiveInteraction(commitment: commitment)
        return commitment
    }

    public mutating func recordInteractive(
        _ duration: RenderPolicyDuration,
        for commitment: RenderPolicyCommitment
    ) throws -> RenderPolicyObservationDecision {
        guard var active else {
            throw RenderingContractError.policyInteractionNotActive
        }
        guard commitment.interactionIdentity == active.commitment.interactionIdentity else {
            throw RenderingContractError.policyInteractionIdentityMismatch
        }
        guard commitment == active.commitment else {
            throw RenderingContractError.policyCommitmentMismatch
        }
        if active.observationCount < configuration.promotionEvidenceCount {
            active.observationCount += 1
        }
        if let previousWorst = active.worstDuration {
            if duration > previousWorst { active.worstDuration = duration }
        } else {
            active.worstDuration = duration
        }
        guard duration > commitment.frozenBudget else {
            self.active = active
            return .retained(commitment)
        }
        active.demoted = true
        guard commitment.rungIndex > 0 else {
            self.active = active
            return .floorReached(commitment)
        }
        let (revision, overflow) = commitment.revision.addingReportingOverflow(1)
        guard !overflow else { throw RenderingContractError.policyRevisionOverflow }
        let demoted = try makeCommitment(
            identity: commitment.interactionIdentity,
            revision: revision,
            rungIndex: commitment.rungIndex - 1
        )
        active.commitment = demoted
        self.active = active
        return .demoted(demoted)
    }

    public mutating func concludeInteraction(
        _ identity: RenderPolicyInteractionIdentity
    ) throws -> RenderPolicyConclusion {
        guard let active else {
            throw RenderingContractError.policyInteractionNotActive
        }
        guard active.commitment.interactionIdentity == identity else {
            throw RenderingContractError.policyInteractionIdentityMismatch
        }
        self.active = nil
        guard let worst = active.worstDuration else {
            return RenderPolicyConclusion(
                endedCommitment: active.commitment,
                nextRungIndex: nextRungIndex,
                disposition: .noEvidence,
                interactiveEstimate: estimator.interactive
            )
        }
        let evidence: RenderPolicyDuration
        if active.observationCount >= configuration.promotionEvidenceCount,
           !active.demoted {
            evidence = worst
        } else if let prior = estimator.interactive, prior > worst {
            evidence = prior
        } else {
            evidence = worst
        }
        estimator.recordInteractive(evidence)
        if active.demoted {
            nextRungIndex = active.commitment.rungIndex
            return conclusion(active.commitment, .demotionPersisted)
        }
        let candidateIndex = active.commitment.rungIndex + 1
        if active.observationCount >= configuration.promotionEvidenceCount,
           configuration.qualityRungs.indices.contains(candidateIndex),
           nextRungFits(worst: worst, from: active.commitment.rungIndex, to: candidateIndex) {
            nextRungIndex = candidateIndex
            return conclusion(active.commitment, .promoted)
        }
        nextRungIndex = active.commitment.rungIndex
        return conclusion(active.commitment, .retained)
    }

    @discardableResult
    public mutating func recordSettled(
        _ duration: RenderPolicyDuration
    ) throws -> RenderPolicySettledObservationDecision {
        guard active == nil else {
            throw RenderingContractError.settledObservationDuringInteraction
        }
        estimator.recordSettled(duration)
        return duration <= configuration.settledBudget ? .withinBudget : .overBudget
    }

    public func snapshot() -> RenderPolicySnapshot {
        RenderPolicySnapshot(
            configurationIdentity: configuration.contentIdentity,
            nextRungIndex: nextRungIndex,
            activeCommitment: active?.commitment,
            estimator: estimator
        )
    }

    private func makeCommitment(
        identity: RenderPolicyInteractionIdentity,
        revision: UInt64,
        rungIndex: Int
    ) throws -> RenderPolicyCommitment {
        try RenderPolicyCommitment(
            interactionIdentity: identity,
            revision: revision,
            rungIndex: rungIndex,
            quality: configuration.qualityRungs[rungIndex],
            frozenBudget: configuration.interactiveBudget
        )
    }

    private mutating func conclusion(
        _ commitment: RenderPolicyCommitment,
        _ disposition: RenderPolicyConclusionDisposition
    ) -> RenderPolicyConclusion {
        RenderPolicyConclusion(
            endedCommitment: commitment,
            nextRungIndex: nextRungIndex,
            disposition: disposition,
            interactiveEstimate: estimator.interactive
        )
    }

    private func nextRungFits(worst: RenderPolicyDuration, from: Int, to: Int) -> Bool {
        let currentWork = configuration.qualityRungs[from].maximumTotalSamples
        let candidateWork = configuration.qualityRungs[to].maximumTotalSamples
        let predicted = worst.nanoseconds.multipliedFullWidth(by: candidateWork)
        let admitted = configuration.interactiveBudget.nanoseconds
            .multipliedFullWidth(by: currentWork)
        if predicted.high != admitted.high { return predicted.high < admitted.high }
        return predicted.low <= admitted.low
    }

    private struct ActiveInteraction: Sendable {
        var commitment: RenderPolicyCommitment
        var observationCount: UInt64 = 0
        var worstDuration: RenderPolicyDuration?
        var demoted = false
    }
}
