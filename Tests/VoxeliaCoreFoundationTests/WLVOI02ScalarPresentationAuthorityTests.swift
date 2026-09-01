// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaRendering

@Suite("WLVOI-02 target-scoped presentation authority", .serialized)
struct WLVOI02ScalarPresentationAuthorityTests {
    private func opaque(_ domain: String, _ label: String) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: Array(label.utf8)
        )
    }

    private func target(_ label: String) throws -> ScalarPresentationTargetIdentity {
        try ScalarPresentationTargetIdentity(
            opaqueIdentity: opaque("voxelia.tests.wlvoi.presentation-target.v1", label)
        )
    }

    private func transaction(_ label: String) throws -> ScalarPresentationTransactionIdentity {
        try ScalarPresentationTransactionIdentity(
            opaqueIdentity: opaque("voxelia.tests.wlvoi.presentation-transaction.v1", label)
        )
    }

    private func mapping(
        centre: Double,
        classification: PresentationMappingOriginClassification = .userDefined
    ) throws -> ScalarPresentationMapping {
        try ScalarPresentationMapping(
            displayMapping: .window(
                WindowMapping(centre: centre, width: 400, function: .linear)
            ),
            materialMapping: nil,
            origin: PresentationMappingOrigin(
                classification: classification,
                provenance: ScalarProvenanceIdentity(
                    opaqueIdentity: opaque(
                        "voxelia.tests.wlvoi.presentation-state.v1",
                        "\(classification)-\(centre)"
                    )
                )
            ),
            fidelity: .exact
        )
    }

    private func begun(
        _ decision: ScalarPresentationBeginDecision
    ) throws -> ScalarPresentationTransaction {
        guard case .begun(let transaction) = decision else {
            Issue.record("Expected a begun transaction")
            throw ScalarPresentationContractError.presentationTransactionMismatch
        }
        return transaction
    }

    private func applied(
        _ decision: ScalarPresentationMutationDecision
    ) throws -> ScalarPresentationSnapshot {
        guard case .applied(let snapshot) = decision else {
            Issue.record("Expected an applied presentation snapshot")
            throw ScalarPresentationContractError.presentationTransactionMismatch
        }
        return snapshot
    }

    @Test("begin update commit advances state and suppresses stale work")
    func updateAndCommit() async throws {
        let target = try target("viewport-a")
        let initial = try mapping(centre: 40, classification: .restoredDefault)
        let authority = try ScalarPresentationAuthority(
            targetIdentity: target,
            initialMapping: initial,
            resetMapping: initial
        )
        let generationOne = try ScalarPresentationGeneration(1)
        let permit = try begun(
            await authority.begin(
                transactionIdentity: transaction("gesture-a"),
                targetIdentity: target,
                expectedGeneration: generationOne
            )
        )
        let generationTwoSnapshot = try applied(
            await authority.update(
                permit,
                expectedGeneration: generationOne,
                mapping: mapping(centre: 400)
            )
        )
        #expect(generationTwoSnapshot.generation.rawValue == 2)
        #expect(generationTwoSnapshot.mapping.window?.centre == 400)
        let staleUpdate = try await authority.update(
            permit,
            expectedGeneration: generationOne,
            mapping: mapping(centre: 500)
        )
        #expect(
            staleUpdate == .suppressed(
                .stale(
                    expected: generationOne,
                    actual: generationTwoSnapshot.generation
                )
            )
        )
        let committed = try await authority.commit(
            permit,
            expectedGeneration: generationTwoSnapshot.generation
        )
        #expect(committed == .applied(generationTwoSnapshot))
        let repeatedCommit = try await authority.commit(
            permit,
            expectedGeneration: generationTwoSnapshot.generation
        )
        #expect(repeatedCommit == .suppressed(.committed))
    }

    @Test("cancel restores begin mapping as a new generation and reset replaces mapping")
    func cancelAndReset() async throws {
        let target = try target("viewport-b")
        let initial = try mapping(centre: 40, classification: .restoredDefault)
        let authority = try ScalarPresentationAuthority(
            targetIdentity: target,
            initialMapping: initial,
            resetMapping: initial
        )
        let generationOne = try ScalarPresentationGeneration(1)
        let permit = try begun(
            await authority.begin(
                transactionIdentity: transaction("gesture-b"),
                targetIdentity: target,
                expectedGeneration: generationOne
            )
        )
        await #expect(
            throws: ScalarPresentationContractError.presentationTransactionAlreadyActive
        ) {
            try await authority.reset(
                targetIdentity: target,
                expectedGeneration: generationOne
            )
        }
        let updated = try applied(
            await authority.update(
                permit,
                expectedGeneration: generationOne,
                mapping: mapping(centre: 800)
            )
        )
        let cancelled = try applied(
            await authority.cancel(
                permit,
                expectedGeneration: updated.generation
            )
        )
        #expect(cancelled.generation.rawValue == 3)
        #expect(cancelled.mapping == initial)
        let repeatedCancel = try await authority.cancel(
            permit,
            expectedGeneration: cancelled.generation
        )
        #expect(repeatedCancel == .suppressed(.cancelled))

        let changed = try begun(
            await authority.begin(
                transactionIdentity: transaction("gesture-c"),
                targetIdentity: target,
                expectedGeneration: cancelled.generation
            )
        )
        let changedSnapshot = try applied(
            await authority.update(
                changed,
                expectedGeneration: cancelled.generation,
                mapping: mapping(centre: 1_200)
            )
        )
        _ = try applied(
            await authority.commit(
                changed,
                expectedGeneration: changedSnapshot.generation
            )
        )
        let reset = try applied(
            await authority.reset(
                targetIdentity: target,
                expectedGeneration: changedSnapshot.generation
            )
        )
        #expect(reset.generation.rawValue == 5)
        #expect(reset.mapping == initial)
    }

    @Test("authority is target-scoped rejects overlap and closes terminally")
    func targetAndTerminalSemantics() async throws {
        let scopedTarget = try target("viewport-c")
        let otherTarget = try target("viewport-d")
        let initial = try mapping(centre: 40)
        let authority = try ScalarPresentationAuthority(
            targetIdentity: scopedTarget,
            initialMapping: initial,
            resetMapping: initial
        )
        let generation = try ScalarPresentationGeneration(1)
        await #expect(throws: ScalarPresentationContractError.presentationTargetMismatch) {
            try await authority.begin(
                transactionIdentity: transaction("foreign"),
                targetIdentity: otherTarget,
                expectedGeneration: generation
            )
        }
        let active = try begun(
            await authority.begin(
                transactionIdentity: transaction("active"),
                targetIdentity: scopedTarget,
                expectedGeneration: generation
            )
        )
        await #expect(
            throws: ScalarPresentationContractError.presentationTransactionAlreadyActive
        ) {
            try await authority.begin(
                transactionIdentity: transaction("overlap"),
                targetIdentity: scopedTarget,
                expectedGeneration: generation
            )
        }
        let closed = await authority.close()
        #expect(closed.isClosed)
        #expect(closed.activeTransactionIdentity == nil)
        #expect(await authority.close() == closed)
        let closedUpdate = try await authority.update(
            active,
            expectedGeneration: generation,
            mapping: mapping(centre: 100)
        )
        #expect(closedUpdate == .suppressed(.closed))
        let closedBegin = try await authority.begin(
            transactionIdentity: transaction("after-close"),
            targetIdentity: scopedTarget,
            expectedGeneration: generation
        )
        #expect(closedBegin == .suppressed(.closed))
    }

    @Test("mapping updates leave immutable source bytes and identity untouched")
    func sourceImmutability() async throws {
        let volume = try PH03Fixture.volume(
            dimensions: (2, 2, 2),
            values: [0, 1, 2, 3, 4, 5, 6, 7]
        )
        let sourceIdentity = volume.sourceIdentity
        let contentIdentity = volume.contentIdentity
        let storageIdentity = volume.storage.contentDigest
        let target = try target("viewport-e")
        let initial = try mapping(centre: 40)
        let authority = try ScalarPresentationAuthority(
            targetIdentity: target,
            initialMapping: initial,
            resetMapping: initial
        )
        let generation = try ScalarPresentationGeneration(1)
        let permit = try begun(
            await authority.begin(
                transactionIdentity: transaction("source-independent"),
                targetIdentity: target,
                expectedGeneration: generation
            )
        )
        _ = try applied(
            await authority.update(
                permit,
                expectedGeneration: generation,
                mapping: mapping(centre: 400)
            )
        )
        #expect(volume.sourceIdentity == sourceIdentity)
        #expect(volume.contentIdentity == contentIdentity)
        #expect(volume.storage.contentDigest == storageIdentity)
        #expect(try volume.storedInteger(x: 1, y: 1, z: 1) == 7)
    }
}
