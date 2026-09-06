// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaInteraction
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PA04 renderer-neutral interaction transactions")
struct PA04InteractionTransactionTests {
    private func opaque(_ domain: String, _ label: String) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: Array(label.utf8)
        )
    }

    private func session(_ label: String) throws -> InteractionSessionIdentity {
        try InteractionSessionIdentity(
            opaqueIdentity: opaque(
                "voxelia.tests.pa04.interaction-session-seed.v1",
                label
            )
        )
    }

    private func gesture(_ label: String) throws -> InteractionGestureIdentity {
        try InteractionGestureIdentity(
            opaqueIdentity: opaque(
                "voxelia.tests.pa04.interaction-gesture-seed.v1",
                label
            )
        )
    }

    private func state(
        originX: Double = 0,
        columns: Int = 2,
        highOpacity: Double = 1
    ) throws -> InteractionRenderState {
        try InteractionRenderState(
            camera: ParallelRenderCamera(
                nearPlaneOrigin: FinitePoint3D(x: originX, y: 0, z: 0),
                columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
                rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
                viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
                columnSpacing: 1,
                rowSpacing: 1,
                depth: 10
            ),
            viewport: RenderViewport(columns: columns, rows: 2),
            transferFunction: RenderTransferFunction(controlPoints: [
                RenderTransferControlPoint(
                    scalar: 0,
                    value: RenderLinearRGBA(
                        red: 0,
                        green: 0,
                        blue: 0,
                        opacity: 0
                    )
                ),
                RenderTransferControlPoint(
                    scalar: 1,
                    value: RenderLinearRGBA(
                        red: 1,
                        green: 1,
                        blue: 1,
                        opacity: highOpacity
                    )
                ),
            ])
        )
    }

    @Test("opaque identities are deterministic and domain separated")
    func opaqueIdentityContract() throws {
        let firstSession = try session("same")
        let repeatedSession = try session("same")
        let differentSession = try session("different")
        let sameSeedAsGesture = try gesture("same")

        #expect(firstSession == repeatedSession)
        #expect(firstSession != differentSession)
        #expect(firstSession.digest != sameSeedAsGesture.digest)
        #expect(firstSession.description == firstSession.digest.hex)
        #expect(sameSeedAsGesture.description == sameSeedAsGesture.digest.hex)
    }

    @Test("epoch and revision values are nonzero monotonic and overflow checked")
    func monotonicVersionContract() throws {
        #expect(throws: InteractionContractError.invalidEpoch) {
            try InteractionEpoch(0)
        }
        #expect(try InteractionEpoch(1).advanced().rawValue == 2)
        #expect(throws: InteractionContractError.epochOverflow) {
            try InteractionEpoch(UInt64.max).advanced()
        }

        #expect(throws: InteractionContractError.invalidRevision) {
            try InteractionRevision(0)
        }
        #expect(try InteractionRevision(1).advanced().rawValue == 2)
        #expect(throws: InteractionContractError.revisionOverflow) {
            try InteractionRevision(UInt64.max).advanced()
        }
    }

    @Test("immutable state identity covers camera viewport and transfer function")
    func immutableStateIdentity() throws {
        let baseline = try state()
        #expect(baseline == (try state()))
        #expect(baseline.contentIdentity != (try state(originX: 1)).contentIdentity)
        #expect(baseline.contentIdentity != (try state(columns: 3)).contentIdentity)
        #expect(baseline.contentIdentity != (try state(highOpacity: 0.5)).contentIdentity)
    }

    @Test("gesture epochs deterministically own domain-separated render-policy identities")
    func renderPolicyIdentityBridge() async throws {
        let sharedSession = try session("policy-bridge")
        let sharedGesture = try gesture("policy-bridge")
        let firstTransaction = InteractionTransactionSession(
            sessionIdentity: sharedSession
        )
        let secondTransaction = InteractionTransactionSession(
            sessionIdentity: sharedSession
        )
        let first = try await firstTransaction.begin(
            gestureIdentity: sharedGesture,
            state: state()
        )
        let independentlyReproduced = try await secondTransaction.begin(
            gestureIdentity: sharedGesture,
            state: state(originX: 2)
        )
        #expect(
            first.renderPolicyInteractionIdentity
                == independentlyReproduced.renderPolicyInteractionIdentity
        )
        #expect(first.renderPolicyInteractionIdentity.digest != sharedGesture.digest)

        _ = try await firstTransaction.end(first)
        let nextEpoch = try await firstTransaction.begin(
            gestureIdentity: sharedGesture,
            state: state()
        )
        #expect(
            nextEpoch.renderPolicyInteractionIdentity
                != first.renderPolicyInteractionIdentity
        )

        let differentGestureTransaction = InteractionTransactionSession(
            sessionIdentity: sharedSession
        )
        let differentGesture = try await differentGestureTransaction.begin(
            gestureIdentity: gesture("other-policy-bridge"),
            state: state()
        )
        #expect(
            differentGesture.renderPolicyInteractionIdentity
                != first.renderPolicyInteractionIdentity
        )
    }

    @Test("updates are latest wins and end yields the exact settled state")
    func latestWinsAndSettledHandoff() async throws {
        let transaction = InteractionTransactionSession(
            sessionIdentity: try session("latest")
        )
        let gestureIdentity = try gesture("drag")
        let initialState = try state()
        let updatedState = try state(originX: 2, columns: 3, highOpacity: 0.75)

        let initial = try await transaction.begin(
            gestureIdentity: gestureIdentity,
            state: initialState
        )
        #expect(initial.epoch.rawValue == 1)
        #expect(initial.revision.rawValue == 1)
        #expect(try await transaction.intentDecision(for: initial) == .current)

        let updated = try await transaction.update(from: initial, state: updatedState)
        #expect(updated.epoch == initial.epoch)
        #expect(updated.revision.rawValue == 2)
        #expect(
            updated.renderPolicyInteractionIdentity
                == initial.renderPolicyInteractionIdentity
        )
        #expect(
            try await transaction.intentDecision(for: initial)
                == .suppressed(.superseded)
        )
        #expect(try await transaction.intentDecision(for: updated) == .current)
        await #expect(throws: InteractionContractError.staleRevision) {
            try await transaction.update(from: initial, state: initialState)
        }

        let handoff = try await transaction.end(updated)
        #expect(handoff.intent == updated)
        #expect(handoff.state == updatedState)
        #expect(try await transaction.end(updated) == handoff)
        #expect(
            try await transaction.intentDecision(for: updated)
                == .suppressed(.ended)
        )
        #expect(
            try await transaction.settledHandoffDecision(for: handoff)
                == .admitted
        )

        let next = try await transaction.begin(
            gestureIdentity: try gesture("next"),
            state: initialState
        )
        #expect(next.epoch.rawValue == 2)
        #expect(next.revision.rawValue == 1)
        #expect(
            next.renderPolicyInteractionIdentity
                != updated.renderPolicyInteractionIdentity
        )
        #expect(
            try await transaction.settledHandoffDecision(for: handoff)
                == .suppressed(.superseded)
        )
    }

    @Test("cancellation is idempotent and the next gesture advances the epoch")
    func cancellationContract() async throws {
        let transaction = InteractionTransactionSession(
            sessionIdentity: try session("cancel")
        )
        let first = try await transaction.begin(
            gestureIdentity: gesture("first"),
            state: state()
        )
        let cancellation = try await transaction.cancel(first)
        #expect(cancellation.reason == .explicitlyCancelled)
        #expect(try await transaction.cancel(first) == cancellation)
        #expect(
            try await transaction.intentDecision(for: first)
                == .suppressed(.explicitlyCancelled)
        )

        let second = try await transaction.begin(
            gestureIdentity: gesture("second"),
            state: state(originX: 1)
        )
        #expect(second.epoch.rawValue == 2)
        #expect((await transaction.snapshot()).cancellation == nil)
    }

    @Test("one active gesture and exact update authority are enforced")
    func mutationAuthority() async throws {
        let sharedSession = try session("authority")
        let transaction = InteractionTransactionSession(sessionIdentity: sharedSession)
        let current = try await transaction.begin(
            gestureIdentity: gesture("current"),
            state: state()
        )
        await #expect(throws: InteractionContractError.gestureAlreadyActive) {
            try await transaction.begin(
                gestureIdentity: self.gesture("second"),
                state: self.state(originX: 1)
            )
        }

        let foreignSession = InteractionTransactionSession(
            sessionIdentity: try session("foreign")
        )
        let foreignIntent = try await foreignSession.begin(
            gestureIdentity: gesture("current"),
            state: state()
        )
        await #expect(throws: InteractionContractError.sessionIdentityMismatch) {
            try await transaction.update(from: foreignIntent, state: self.state())
        }

        let wrongGesture = InteractionTransactionSession(sessionIdentity: sharedSession)
        let wrongGestureIntent = try await wrongGesture.begin(
            gestureIdentity: gesture("wrong"),
            state: state()
        )
        await #expect(throws: InteractionContractError.gestureIdentityMismatch) {
            try await transaction.update(from: wrongGestureIntent, state: self.state())
        }

        let wrongState = InteractionTransactionSession(sessionIdentity: sharedSession)
        let wrongStateIntent = try await wrongState.begin(
            gestureIdentity: current.gestureIdentity,
            state: state(originX: 3)
        )
        await #expect(throws: InteractionContractError.intentMismatch) {
            try await transaction.update(from: wrongStateIntent, state: self.state())
        }

        let futureRevision = try await wrongState.update(
            from: wrongStateIntent,
            state: state(originX: 4)
        )
        await #expect(throws: InteractionContractError.revisionMismatch) {
            try await transaction.update(from: futureRevision, state: self.state())
        }

        _ = try await transaction.end(current)
        let epochTwo = try await transaction.begin(
            gestureIdentity: current.gestureIdentity,
            state: state()
        )
        #expect(epochTwo.epoch.rawValue == 2)
        await #expect(throws: InteractionContractError.epochMismatch) {
            try await transaction.update(from: current, state: self.state())
        }
    }

    @Test("close is terminal idempotent and suppresses all outstanding authority")
    func terminalCloseContract() async throws {
        let transaction = InteractionTransactionSession(
            sessionIdentity: try session("close")
        )
        let intent = try await transaction.begin(
            gestureIdentity: gesture("active"),
            state: state()
        )
        let closure = try await transaction.close()
        #expect(closure.cancellation?.intent == intent)
        #expect(closure.cancellation?.reason == .sessionClosed)
        #expect(try await transaction.close() == closure)
        #expect(
            try await transaction.intentDecision(for: intent)
                == .suppressed(.sessionClosed)
        )
        #expect((await transaction.snapshot()).isClosed)

        await #expect(throws: InteractionContractError.sessionClosed) {
            try await transaction.begin(
                gestureIdentity: self.gesture("later"),
                state: self.state()
            )
        }
        await #expect(throws: InteractionContractError.sessionClosed) {
            try await transaction.end(intent)
        }
        await #expect(throws: InteractionContractError.sessionClosed) {
            try await transaction.cancel(intent)
        }
    }

    @Test("closing after settlement invalidates the unconsumed handoff")
    func closeInvalidatesHandoff() async throws {
        let transaction = InteractionTransactionSession(
            sessionIdentity: try session("settled-close")
        )
        let intent = try await transaction.begin(
            gestureIdentity: gesture("settled"),
            state: state()
        )
        let handoff = try await transaction.end(intent)
        #expect(try await transaction.settledHandoffDecision(for: handoff) == .admitted)
        let closure = try await transaction.close()
        #expect(closure.cancellation == nil)
        #expect(
            try await transaction.settledHandoffDecision(for: handoff)
                == .suppressed(.sessionClosed)
        )
    }

    @Test("payload-free refusal identities are stable exhaustive and globally unique")
    func refusalRegistryContract() {
        let errors: [InteractionContractError] = [
            .invalidEpoch,
            .epochOverflow,
            .invalidRevision,
            .revisionOverflow,
            .gestureAlreadyActive,
            .gestureNotActive,
            .sessionIdentityMismatch,
            .gestureIdentityMismatch,
            .epochMismatch,
            .staleRevision,
            .revisionMismatch,
            .intentMismatch,
            .sessionClosed,
        ]
        let identities = errors.map(InteractionRefusalRegistry.identity(for:))
        #expect(identities == InteractionRefusalRegistry.all)
        #expect(identities.first?.code == "VOX-INT-001")
        #expect(identities.last?.code == "VOX-INT-013")
        #expect(Set(identities.map(\.code)).count == identities.count)

        let allRows = [
            VoxeliaRefusalRegistry.all,
            StorageRefusalRegistry.all,
            ExecutionRefusalRegistry.all,
            ImagingRefusalRegistry.all,
            GeometryRefusalRegistry.all,
            CPURefusalRegistry.all,
            RenderingRefusalRegistry.all,
            InteractionRefusalRegistry.all,
            MetalRefusalRegistry.all,
        ].flatMap { $0 }
        #expect(allRows.count == 172)
        #expect(Set(allRows.map(\.code)).count == allRows.count)
    }
}
