// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaRendering

@Suite("PH06 renderer-neutral render policy")
struct PH06RenderPolicyTests {
    private func duration(_ value: UInt64) throws -> RenderPolicyDuration {
        try RenderPolicyDuration(nanoseconds: value)
    }

    private func identity(_ byte: UInt8) throws -> RenderPolicyInteractionIdentity {
        try RenderPolicyInteractionIdentity(
            opaqueIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.tests.ph06.interaction.v1"),
                canonicalPayload: [byte]
            )
        )
    }

    private func quality(step: Double, pixels: UInt64, samples: UInt64) throws
        -> RenderQualityCommitment
    {
        try RenderQualityCommitment(
            sampleStepLength: step,
            referenceSampleLength: 1,
            maximumPixelCount: pixels,
            maximumSamplesPerRay: samples,
            maximumTotalSamples: pixels * samples
        )
    }

    private func configuration(
        evidence: UInt64 = 3,
        initial: Int = 1
    ) throws -> RenderPolicyConfiguration {
        try RenderPolicyConfiguration(
            qualityRungs: [
                quality(step: 2, pixels: 2, samples: 5),
                quality(step: 1, pixels: 4, samples: 5),
                quality(step: 0.5, pixels: 8, samples: 5),
            ],
            interactiveBudget: duration(100),
            settledBudget: duration(1_000),
            promotionEvidenceCount: evidence,
            initialRungIndex: initial
        )
    }

    @Test("policy configuration is deterministic and rejects invalid ladders")
    func configurationContract() throws {
        let first = try configuration()
        let second = try configuration()
        #expect(first.contentIdentity == second.contentIdentity)
        #expect(throws: RenderingContractError.invalidPolicyConfiguration) {
            try RenderPolicyConfiguration(
                qualityRungs: [],
                interactiveBudget: duration(1),
                settledBudget: duration(1),
                promotionEvidenceCount: 1,
                initialRungIndex: 0
            )
        }
        #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
            try RenderPolicyConfiguration(
                qualityRungs: [
                    quality(step: 1, pixels: 4, samples: 5),
                    quality(step: 2, pixels: 2, samples: 5),
                ],
                interactiveBudget: duration(1),
                settledBudget: duration(1),
                promotionEvidenceCount: 1,
                initialRungIndex: 0
            )
        }
    }

    @Test("durations are positive and midpoint damping cannot overflow")
    func exactDamping() throws {
        #expect(throws: RenderingContractError.invalidPolicyDuration) {
            try RenderPolicyDuration(nanoseconds: 0)
        }
        var estimator = ModeSeparatedRenderEstimator()
        estimator.recordInteractive(try duration(UInt64.max))
        estimator.recordInteractive(try duration(UInt64.max - 2))
        #expect(estimator.interactive?.nanoseconds == UInt64.max - 1)
    }

    @Test("interactive and settled timing histories remain separate")
    func modeSeparation() throws {
        var estimator = ModeSeparatedRenderEstimator()
        estimator.recordInteractive(try duration(10))
        estimator.recordInteractive(try duration(20))
        estimator.recordSettled(try duration(1_000))
        estimator.recordSettled(try duration(2_000))
        #expect(estimator.estimate(for: .interactive)?.nanoseconds == 15)
        #expect(estimator.estimate(for: .settled)?.nanoseconds == 1_500)
    }

    @Test("begin freezes a deterministic interaction commitment")
    func frozenCommitment() throws {
        var first = RenderPolicy(configuration: try configuration())
        var second = RenderPolicy(configuration: try configuration())
        let interaction = try identity(1)
        let one = try first.beginInteraction(interaction)
        let two = try second.beginInteraction(interaction)
        #expect(one == two)
        #expect(one.revision == 1)
        #expect(one.rungIndex == 1)
        #expect(one.frozenBudget.nanoseconds == 100)
        #expect(throws: RenderingContractError.policyInteractionAlreadyActive) {
            try first.beginInteraction(identity(2))
        }
    }

    @Test("active interaction can only retain or demote quality")
    func demotionOnlyWhileActive() throws {
        var policy = RenderPolicy(configuration: try configuration(evidence: 2))
        let interaction = try identity(1)
        let original = try policy.beginInteraction(interaction)
        guard case .retained(let retained) = try policy.recordInteractive(
            duration(10), for: original
        ) else {
            Issue.record("fitting evidence must retain the commitment")
            return
        }
        #expect(retained.rungIndex == 1)
        #expect(policy.snapshot().nextRungIndex == 1)
        guard case .demoted(let demoted) = try policy.recordInteractive(
            duration(101), for: retained
        ) else {
            Issue.record("over-budget evidence must demote")
            return
        }
        #expect(demoted.rungIndex == 0)
        #expect(demoted.revision == 2)
        #expect(demoted.frozenBudget == original.frozenBudget)
        #expect(policy.snapshot().nextRungIndex == 1)
        let conclusion = try policy.concludeInteraction(interaction)
        #expect(conclusion.disposition == .demotionPersisted)
        #expect(conclusion.nextRungIndex == 0)
    }

    @Test("overload at the lowest offer surfaces the quality floor")
    func qualityFloor() throws {
        var policy = RenderPolicy(configuration: try configuration(initial: 0))
        let interaction = try identity(1)
        let commitment = try policy.beginInteraction(interaction)
        guard case .floorReached(let floor) = try policy.recordInteractive(
            duration(101), for: commitment
        ) else {
            Issue.record("lowest-rung overload must surface the floor")
            return
        }
        #expect(floor == commitment)
        #expect(try policy.concludeInteraction(interaction).nextRungIndex == 0)
    }

    @Test("quality promotion occurs once after sufficient fitting evidence")
    func promotionAfterInteraction() throws {
        var policy = RenderPolicy(configuration: try configuration(evidence: 3))
        let interaction = try identity(1)
        let commitment = try policy.beginInteraction(interaction)
        for value: UInt64 in [40, 45, 50] {
            guard case .retained = try policy.recordInteractive(duration(value), for: commitment)
            else {
                Issue.record("fitting evidence must not change active quality")
                return
            }
            #expect(policy.snapshot().nextRungIndex == 1)
        }
        let conclusion = try policy.concludeInteraction(interaction)
        #expect(conclusion.disposition == .promoted)
        #expect(conclusion.nextRungIndex == 2)
        let next = try policy.beginInteraction(identity(2))
        #expect(next.rungIndex == 2)
    }

    @Test("short evidence cannot promote or lower an established estimate")
    func promotionEvidenceGate() throws {
        var policy = RenderPolicy(configuration: try configuration(evidence: 3))
        let firstID = try identity(1)
        let first = try policy.beginInteraction(firstID)
        _ = try policy.recordInteractive(duration(80), for: first)
        _ = try policy.concludeInteraction(firstID)
        #expect(policy.estimator.interactive?.nanoseconds == 80)

        let secondID = try identity(2)
        let second = try policy.beginInteraction(secondID)
        _ = try policy.recordInteractive(duration(10), for: second)
        let conclusion = try policy.concludeInteraction(secondID)
        #expect(conclusion.disposition == .retained)
        #expect(conclusion.nextRungIndex == 1)
        #expect(conclusion.interactiveEstimate?.nanoseconds == 80)
    }

    @Test("sufficient evidence cannot promote when scaled work misses the budget")
    func promotionRespectsBudget() throws {
        var policy = RenderPolicy(configuration: try configuration(evidence: 3))
        let interaction = try identity(1)
        let commitment = try policy.beginInteraction(interaction)
        for _ in 0..<3 {
            _ = try policy.recordInteractive(duration(60), for: commitment)
        }
        let conclusion = try policy.concludeInteraction(interaction)
        #expect(conclusion.disposition == .retained)
        #expect(conclusion.nextRungIndex == 1)
    }

    @Test("promotion prediction uses overflow-safe work ratios")
    func overflowSafePromotionPrediction() throws {
        let lower = try RenderQualityCommitment(
            sampleStepLength: 2,
            referenceSampleLength: 1,
            maximumPixelCount: 1,
            maximumSamplesPerRay: 1,
            maximumTotalSamples: UInt64.max - 1
        )
        let higher = try RenderQualityCommitment(
            sampleStepLength: 1,
            referenceSampleLength: 1,
            maximumPixelCount: 1,
            maximumSamplesPerRay: 1,
            maximumTotalSamples: UInt64.max
        )
        let config = try RenderPolicyConfiguration(
            qualityRungs: [lower, higher],
            interactiveBudget: duration(UInt64.max),
            settledBudget: duration(UInt64.max),
            promotionEvidenceCount: 1,
            initialRungIndex: 0
        )
        var policy = RenderPolicy(configuration: config)
        let interaction = try identity(1)
        let commitment = try policy.beginInteraction(interaction)
        _ = try policy.recordInteractive(duration(UInt64.max - 1), for: commitment)
        #expect(try policy.concludeInteraction(interaction).disposition == .promoted)
    }

    @Test("foreign identities, stale commitments and settled overlap fail closed")
    func authorityRefusals() throws {
        var policy = RenderPolicy(configuration: try configuration())
        let firstID = try identity(1)
        let commitment = try policy.beginInteraction(firstID)
        #expect(throws: RenderingContractError.settledObservationDuringInteraction) {
            try policy.recordSettled(duration(10))
        }
        #expect(throws: RenderingContractError.policyInteractionIdentityMismatch) {
            try policy.concludeInteraction(identity(2))
        }
        guard case .demoted(let demoted) = try policy.recordInteractive(
            duration(101), for: commitment
        ) else {
            Issue.record("expected demotion")
            return
        }
        #expect(throws: RenderingContractError.policyCommitmentMismatch) {
            try policy.recordInteractive(duration(10), for: commitment)
        }
        _ = try policy.concludeInteraction(firstID)
        #expect(throws: RenderingContractError.policyInteractionNotActive) {
            try policy.recordInteractive(duration(10), for: demoted)
        }
    }

    @Test("settled evidence is admitted only outside interaction")
    func settledEvidence() throws {
        var policy = RenderPolicy(configuration: try configuration())
        #expect(try policy.recordSettled(duration(400)) == .withinBudget)
        #expect(try policy.recordSettled(duration(1_600)) == .overBudget)
        #expect(policy.estimator.settled?.nanoseconds == 1_000)
        #expect(policy.estimator.interactive == nil)
    }

    @Test("settled quality is explicit and does not alter interactive authority")
    func explicitSettledQuality() throws {
        let settled = try quality(step: 0.25, pixels: 16, samples: 5)
        let configured = try RenderPolicyConfiguration(
            qualityRungs: [
                quality(step: 2, pixels: 2, samples: 5),
                quality(step: 1, pixels: 4, samples: 5),
            ],
            settledQuality: settled,
            interactiveBudget: duration(100),
            settledBudget: duration(1_000),
            promotionEvidenceCount: 2,
            initialRungIndex: 0
        )
        var policy = RenderPolicy(configuration: configured)
        #expect(configured.settledQuality == settled)
        #expect(try policy.beginInteraction(identity(9)).quality == configured.qualityRungs[0])
    }

    @Test("policy refusal identities append without renumbering")
    func refusalRegistry() {
        let acceptedPH06Prefix = Array(RenderingRefusalRegistry.all.prefix(31))
        #expect(acceptedPH06Prefix.count == 31)
        #expect(acceptedPH06Prefix[21].code == "VOX-REN-022")
        #expect(acceptedPH06Prefix.last?.code == "VOX-REN-031")
        #expect(Set(acceptedPH06Prefix.map(\.code)).count == 31)
    }
}
