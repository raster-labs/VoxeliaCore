// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
@testable import VoxeliaMetal
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Bounded positive presentation ordering and retry fencing", .serialized)
struct RenderPresentationPipelineTests {
    private struct Fixture: Sendable {
        let authority: RenderPresentationAuthority
        let gate: LatestWinsExecutionGate
        let surface: RenderPresentationSurfaceIdentity
        let request: RenderRequest

        init(capacity: Int = 2) throws {
            func identity(_ name: String) throws -> VoxeliaOpaqueIdentity {
                try .init(domain: .init("voxelia.tests.pipeline.\(name).v1"), canonicalPayload: [1])
            }
            let session = try ExecutionSessionIdentity(opaqueIdentity: identity("session"))
            surface = try .init(opaqueIdentity: identity("surface"))
            gate = LatestWinsExecutionGate(sessionIdentity: session)
            authority = try .init(authorityIdentity: .init(opaqueIdentity: identity("authority")),
                surfaceIdentity: surface, sessionIdentity: session, capacity: 8,
                maximumInFlightPresentations: capacity)
            let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 0, y: 0, z: 0),
                columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
                viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 1)
            let transfer = try RenderTransferFunction(controlPoints: [
                .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
                .init(scalar: 1, value: .init(red: 1, green: 1, blue: 1, opacity: 1))])
            request = try .init(scene: .init(volume: PH03Fixture.volume(dimensions: (2, 2, 2), values: [1, 1, 1, 1, 1, 1, 1, 1]),
                camera: camera, transferFunction: transfer, background: .init(red: 0, green: 0, blue: 0, opacity: 0)),
                viewport: .init(columns: 1, rows: 1), quality: .init(sampleStepLength: 1, referenceSampleLength: 1,
                    maximumPixelCount: 1, maximumSamplesPerRay: 1, maximumTotalSamples: 1),
                outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
        }

        func permit(commit: Bool = true, scheduled: Bool = true, tracked: Bool = false) async throws -> RenderPresentationPermit {
            let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
            if tracked { try await authority.beginPresentationOperation(ticket) }
            guard case .completed(let completed) = try await gate.completionDecision(for: ticket) else {
                throw RenderingContractError.presentationPermitMismatch
            }
            let completion = try CompletedRenderExecution(permit: completed,
                result: .init(request: request, output: .presentationCompleted, accountedSamples: 1))
            guard case .admitted(let permit) = try await authority.admit(completion, on: surface) else {
                throw RenderingContractError.presentationPermitMismatch
            }
            if commit {
                guard case .committed = try await authority.commitForPresentation(permit) else {
                    throw RenderingContractError.presentationCommitMismatch
                }
                if scheduled { await authority.presentationWasScheduled(permit) }
            }
            return permit
        }
    }

    private func primedFirst(_ f: Fixture, scheduled: Bool = true) async throws -> RenderPresentationPermit {
        let seed = try await f.permit()
        let first = try await f.permit(commit: false)
        let waiting = Task { try await f.authority.commitForPresentation(first) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        _ = try await f.authority.recordPresented(seed, at: .init(nanoseconds: 1))
        guard case .committed = try await waiting.value else {
            throw RenderingContractError.presentationCommitMismatch
        }
        if scheduled { await f.authority.presentationWasScheduled(first) }
        return first
    }

    private func until(_ condition: @Sendable () async -> Bool) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw RenderingContractError.presentationCommitMismatch
    }

    @Test("only one and two are admitted; default single-commit behavior remains")
    func capacityAndDefault() async throws {
        #expect(throws: RenderingContractError.invalidPresentationCapacity) { try Fixture(capacity: 0) }
        #expect(throws: RenderingContractError.invalidPresentationCapacity) { try Fixture(capacity: 3) }
        let one = try Fixture(capacity: 1)
        let first = try await one.permit()
        let second = try await one.permit(commit: false)
        await #expect(throws: RenderingContractError.presentationAlreadyCommitted) {
            try await one.authority.commitForPresentation(second)
        }
        _ = try await one.authority.recordPresented(first, at: .init(nanoseconds: 100))
        #expect(await one.authority.snapshot().recordedTotal == 1)
        let two = try Fixture()
        _ = try await primedFirst(two); _ = try await two.permit()
        let third = try await two.permit(commit: false)
        await #expect(throws: RenderingContractError.presentationAlreadyCommitted) {
            try await two.authority.commitForPresentation(third)
        }
        #expect(await two.authority.presentationPipelineState().committedGenerations.count == 2)
        await two.authority.invalidatePresentationPipeline()
    }

    @Test("later positive arrival waits for the earlier physical commit and records actual order")
    func callbackArrivalReordering() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 200)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        #expect(await f.authority.snapshot().recordedTotal == 1)
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        _ = try await later.value
        let snapshot = await f.authority.snapshot()
        #expect(snapshot.retainedObservations.map(\.generation.rawValue) == [1, 2, 3])
        #expect(snapshot.retainedObservations.map(\.presentedInstant.nanoseconds) == [1, 100, 200])
        #expect(snapshot.retainedObservations.allSatisfy { $0.evidence == .onGlass })
        #expect(await f.authority.presentationPipelineState().committedGenerations.isEmpty)
    }

    @Test("nonmonotonic physical times revoke both waiters without publishing their buffered results")
    func physicalOrderRefusal() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 50)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        await #expect(throws: RenderingContractError.nonMonotonicPresentedInstant) {
            try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        }
        await #expect(throws: RenderingContractError.nonMonotonicPresentedInstant) { try await later.value }
        #expect(await f.authority.snapshot().recordedTotal == 1)
        #expect(await f.authority.presentationPipelineState().failed)
    }

    @Test("cancelling a buffered positive joins its continuation and poisons remaining commits")
    func bufferedCancellation() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 200)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        later.cancel()
        await #expect(throws: CancellationError.self) { try await later.value }
        await #expect(throws: RenderingContractError.presentationCommitMismatch) {
            try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        }
        #expect(await f.authority.presentationPipelineState().committedGenerations.isEmpty)
    }

    @Test("a reserved retry blocks exactly one newer physical commit until actual positive completion")
    func retryFence() async throws {
        let f = try Fixture(), first = try await f.permit()
        try await f.authority.beginPresentationRetry(first)
        let second = try await f.permit(commit: false)
        let newer = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        #expect(await f.authority.presentationPipelineState().committedGenerations.map(\.rawValue) == [1])
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        guard case .committed = try await newer.value else { Issue.record("newer commit suppressed"); return }
        await f.authority.presentationWasScheduled(second)
        _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
        #expect(await f.authority.snapshot().recordedTotal == 2)
        #expect(await f.authority.presentationPipelineState().retryGeneration == nil)
    }

    @Test("retry is forbidden once a newer physical commit exists, including after its callback arrives")
    func oldRetryRefusal() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 200)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        await #expect(throws: RenderingContractError.presentationCommitMismatch) {
            try await f.authority.beginPresentationRetry(first)
        }
        try await f.authority.abandonPresentationCommit(first)
        await #expect(throws: RenderingContractError.presentationCommitMismatch) { try await later.value }
        #expect(await f.authority.snapshot().recordedTotal == 1)
    }

    @Test("cancelling a precommit retry waiter leaves the older physical commit and fence intact")
    func precommitCancellation() async throws {
        let f = try Fixture(), first = try await f.permit()
        try await f.authority.beginPresentationRetry(first)
        let second = try await f.permit(commit: false)
        let newer = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        newer.cancel()
        await #expect(throws: CancellationError.self) { try await newer.value }
        #expect(await f.authority.presentationPipelineState().failed == false)
        #expect(await f.authority.presentationPipelineState().retryGeneration?.rawValue == 1)
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        #expect(await f.authority.snapshot().recordedTotal == 1)
    }

    @Test("terminal invalidation wakes a retry waiter and refuses late positive publication")
    func terminalInvalidation() async throws {
        let f = try Fixture(), first = try await f.permit()
        try await f.authority.beginPresentationRetry(first)
        let second = try await f.permit(commit: false)
        let newer = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        await f.authority.invalidatePresentationPipeline()
        await #expect(throws: CancellationError.self) { try await newer.value }
        await #expect(throws: RenderingContractError.presentationCommitMismatch) {
            try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        }
        let state = await f.authority.presentationPipelineState()
        #expect(state.committedGenerations.isEmpty && state.retryGeneration == nil && state.commitWaiterCount == 0)
        #expect(await f.authority.snapshot().recordedTotal == 0)
    }

    @Test("duplicate buffered records and zero actual timestamps fail closed")
    func duplicateAndZero() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 200)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        await #expect(throws: RenderingContractError.presentationAlreadyRecorded) {
            try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
        }
        await #expect(throws: RenderingContractError.presentationAlreadyRecorded) { try await later.value }
        await #expect(throws: RenderingContractError.presentationCommitMismatch) {
            try await f.authority.beginPresentationRetry(first)
        }
        let zero = try Fixture(), permit = try await zero.permit()
        await #expect(throws: RenderingContractError.nonMonotonicPresentedInstant) {
            try await zero.authority.recordPresented(permit, at: .init(nanoseconds: 0))
        }
        #expect(await zero.authority.snapshot().recordedTotal == 0)
    }

    @Test("raising a floor retains already committed facts but cannot admit an older successor")
    func committedFloor() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        await f.authority.raiseFloor(to: try .init(4))
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
        #expect(await f.authority.snapshot().recordedTotal == 3)
        await #expect(throws: RenderingContractError.presentationPermitMismatch) { try await f.permit() }
    }

    @Test("initial physical submission acknowledgement precedes every newer commit")
    func initialSubmissionFence() async throws {
        let f = try Fixture(), first = try await primedFirst(f, scheduled: false)
        let second = try await f.permit(commit: false)
        let newer = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        #expect(await f.authority.presentationPipelineState().committedGenerations.map(\.rawValue) == [2])
        #expect(await f.authority.presentationPipelineState().submissionGeneration?.rawValue == 2)
        await f.authority.presentationWasScheduled(second) // Foreign acknowledgement cannot release it.
        #expect(await f.authority.presentationPipelineState().commitWaiterCount == 1)
        await f.authority.presentationWasScheduled(first)
        guard case .committed = try await newer.value else { Issue.record("newer commit suppressed"); return }
        #expect(await f.authority.snapshot().recordedTotal == 1)
        await f.authority.presentationWasScheduled(second)
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
    }

    @Test("failed initial encoding and terminal close release an initial-submission waiter")
    func initialSubmissionFailure() async throws {
        for close in [false, true] {
            let f = try Fixture(), first = try await f.permit(scheduled: false)
            let second = try await f.permit(commit: false)
            let newer = Task { try await f.authority.commitForPresentation(second) }
            try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
            if close { await f.authority.invalidatePresentationPipeline() }
            else { try await f.authority.abandonPresentationCommit(first) }
            await #expect(throws: (any Error).self) { try await newer.value }
            await f.authority.presentationWasScheduled(first) // Late GPU acknowledgement cannot reopen.
            let state = await f.authority.presentationPipelineState()
            #expect(state.failed && state.committedGenerations.isEmpty && state.submissionGeneration == nil)
            #expect(state.commitWaiterCount == 0 && state.pendingObservationCount == 0)
        }
    }

    @Test("cancelling a newer initial-submission waiter leaves the physical owner intact")
    func initialSubmissionWaitCancellation() async throws {
        let f = try Fixture(), first = try await f.permit(scheduled: false)
        let second = try await f.permit(commit: false)
        let newer = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        newer.cancel()
        await #expect(throws: CancellationError.self) { try await newer.value }
        #expect(await f.authority.presentationPipelineState().submissionGeneration?.rawValue == 1)
        #expect(await f.authority.presentationPipelineState().failed == false)
        await f.authority.presentationWasScheduled(first)
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        #expect(await f.authority.snapshot().recordedTotal == 1)
    }

    @Test("a missing first observation revokes an already positive later operation and drains")
    func missingFirstObservation() async throws {
        let f = try Fixture(), first = try await primedFirst(f), second = try await f.permit()
        let later = Task { try await f.authority.recordPresented(second, at: .init(nanoseconds: 200)) }
        try await until { await f.authority.presentationPipelineState().pendingObservationCount == 1 }
        try await f.authority.abandonPresentationCommit(first)
        await #expect(throws: RenderingContractError.presentationCommitMismatch) { try await later.value }
        let state = await f.authority.presentationPipelineState()
        #expect(state.failed && state.committedGenerations.isEmpty && state.pendingObservationCount == 0)
        #expect(await f.authority.snapshot().recordedTotal == 1)
    }

    @Test("cold burst requires its exact first actual; scheduled receipt and acknowledgement cannot prime")
    func coldPriming() async throws {
        let f = try Fixture(), first = try await f.permit(tracked: true)
        let second = try await f.permit(commit: false, tracked: true)
        let waiting = Task { try await f.authority.commitForPresentation(second) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        await f.authority.presentationWasScheduled(first)
        #expect(await f.authority.presentationPipelineState().isPrimed == false)
        #expect(await f.authority.presentationPipelineState().committedGenerations.map(\.rawValue) == [1])
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100), evidence: .scheduled)
        guard case .committed = try await waiting.value else { Issue.record("second refused"); return }
        await f.authority.finishPresentationOperation(first.completion.permit.ticket)
        await f.authority.presentationWasScheduled(second)
        #expect(await f.authority.presentationPipelineState().isPrimed == false)
        let third = try await f.permit(commit: false, tracked: true)
        let thirdWait = Task { try await f.authority.commitForPresentation(third) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        #expect(await f.authority.presentationPipelineState().committedGenerations.map(\.rawValue) == [2])
        _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
        guard case .committed = try await thirdWait.value else { Issue.record("third refused"); return }
        #expect(await f.authority.presentationPipelineState().isPrimed)
        await f.authority.presentationWasScheduled(third)
        await f.authority.finishPresentationOperation(second.completion.permit.ticket)
        _ = try await f.authority.recordPresented(third, at: .init(nanoseconds: 300))
        await f.authority.finishPresentationOperation(third.completion.permit.ticket)
        #expect(await f.authority.presentationPipelineState().isPrimed == false)
        #expect(await f.authority.presentationPipelineState().activeOperationCount == 0)
    }

    @Test("preparing successor preserves actual priming across empty prefix; full drain re-primes next burst")
    func preparingAndIdle() async throws {
        let f = try Fixture(), first = try await f.permit(tracked: true)
        let preparing = try await f.gate.submit(workloadIdentity: f.request.contentIdentity)
        try await f.authority.beginPresentationOperation(preparing)
        _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
        await f.authority.finishPresentationOperation(first.completion.permit.ticket)
        let held = await f.authority.presentationPipelineState()
        #expect(held.committedGenerations.isEmpty && held.isPrimed && held.activeOperationCount == 1)
        let second = try await f.permit(tracked: true)
        await f.authority.finishPresentationOperation(preparing)
        let third = try await f.permit(tracked: true)
        #expect(await f.authority.presentationPipelineState().committedGenerations.count == 2)
        _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
        _ = try await f.authority.recordPresented(third, at: .init(nanoseconds: 300))
        await f.authority.finishPresentationOperation(second.completion.permit.ticket)
        #expect(await f.authority.presentationPipelineState().isPrimed)
        await f.authority.finishPresentationOperation(third.completion.permit.ticket)
        #expect(await f.authority.presentationPipelineState().isPrimed == false)
        let resumed = try await f.permit(tracked: true)
        let next = try await f.permit(commit: false, tracked: true)
        let waiting = Task { try await f.authority.commitForPresentation(next) }
        try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
        #expect(await f.authority.presentationPipelineState().committedGenerations == [resumed.completion.permit.ticket.generation])
        _ = try await f.authority.recordPresented(resumed, at: .init(nanoseconds: 400))
        _ = try await waiting.value
        await f.authority.presentationWasScheduled(next)
        _ = try await f.authority.recordPresented(next, at: .init(nanoseconds: 500))
        await f.authority.finishPresentationOperation(resumed.completion.permit.ticket)
        await f.authority.finishPresentationOperation(next.completion.permit.ticket)
        #expect(await f.authority.presentationPipelineState().activeOperationCount == 0)
    }

    @Test("priming retry retains both owners; cancellation, zero and close release waiters before owner drain")
    func primingTerminals() async throws {
        for ending in ["cancel", "zero", "close", "abandon", "retry"] {
            let f = try Fixture(), first = try await f.permit(tracked: true)
            let second = try await f.permit(commit: false, tracked: true)
            let waiting = Task { try await f.authority.commitForPresentation(second) }
            try await until { await f.authority.presentationPipelineState().commitWaiterCount == 1 }
            try await f.authority.beginPresentationRetry(first)
            if ending == "cancel" {
                waiting.cancel()
                await #expect(throws: CancellationError.self) { try await waiting.value }
                _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
            } else if ending == "retry" {
                _ = try await f.authority.recordPresented(first, at: .init(nanoseconds: 100))
                _ = try await waiting.value
                await f.authority.presentationWasScheduled(second)
                _ = try await f.authority.recordPresented(second, at: .init(nanoseconds: 200))
            } else {
                if ending == "close" { await f.authority.invalidatePresentationPipeline() }
                if ending == "abandon" { try await f.authority.abandonPresentationCommit(first) }
                if ending == "zero" {
                    await #expect(throws: RenderingContractError.nonMonotonicPresentedInstant) {
                        try await f.authority.recordPresented(first, at: .init(nanoseconds: 0))
                    }
                }
                await #expect(throws: (any Error).self) { try await waiting.value }
                #expect(await f.authority.presentationPipelineState().isPrimed == false)
            }
            // Abort releases authority waiters; it cannot discard live resource owners.
            #expect(await f.authority.presentationPipelineState().activeOperationCount == 2)
            await f.authority.finishPresentationOperation(first.completion.permit.ticket)
            await f.authority.finishPresentationOperation(second.completion.permit.ticket)
            let state = await f.authority.presentationPipelineState()
            #expect(state.activeOperationCount == 0 && state.commitWaiterCount == 0 && !state.isPrimed)
        }
    }

    @Test("exact work registration refuses duplicate and third owners; default one retains its prior bound")
    func operationBounds() async throws {
        let f = try Fixture()
        let a = try await f.gate.submit(workloadIdentity: f.request.contentIdentity)
        let b = try await f.gate.submit(workloadIdentity: f.request.contentIdentity)
        let c = try await f.gate.submit(workloadIdentity: f.request.contentIdentity)
        try await f.authority.beginPresentationOperation(a)
        await #expect(throws: RenderingContractError.presentationAlreadyCommitted) {
            try await f.authority.beginPresentationOperation(a)
        }
        try await f.authority.beginPresentationOperation(b)
        await #expect(throws: RenderingContractError.presentationAlreadyCommitted) {
            try await f.authority.beginPresentationOperation(c)
        }
        #expect(await f.authority.presentationPipelineState().activeOperationCount == 2)
        await f.authority.finishPresentationOperation(a)
        await f.authority.finishPresentationOperation(b)
        let one = try Fixture(capacity: 1)
        try await one.authority.beginPresentationOperation(a)
        try await one.authority.beginPresentationOperation(a)
        #expect(await one.authority.presentationPipelineState().activeOperationCount == 0)
    }

    @Test("two exact drawable leases bound acquisition, resize, invalidation and duplicate finish")
    @MainActor
    func targetLeaseBounds() async throws {
        let f = try Fixture()
        let viewport = try RenderViewport(columns: 1, rows: 1)
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: f.surface,
            viewport: viewport, maximumInFlightPresentations: 2, minimumPresentationDuration: .init(nanoseconds: 16_666_667))
        #expect(throws: RenderingContractError.invalidPresentationCapacity) {
            try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: f.surface,
                viewport: viewport, maximumInFlightPresentations: 2)
        }
        let baseline = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: f.surface,
            viewport: viewport, minimumPresentationDuration: .init(nanoseconds: 16_666_667))
        #expect(baseline.maximumInFlightPresentations == 1 && baseline.minimumPresentationDuration == nil)
        #expect(target.maximumInFlightPresentations == 2)
        let first = try await f.permit(commit: false), second = try await f.permit(commit: false)
        let firstSemantic = try RenderPresentationTargetLeaseDescriptor(target: target.descriptor, permit: first)
        let secondSemantic = try RenderPresentationTargetLeaseDescriptor(target: target.descriptor, permit: second)
        let a = try target.acquire(semantic: firstSemantic, expectedDeviceRegistryID: target.deviceRegistryID)
        let b = try target.acquire(semantic: secondSemantic, expectedDeviceRegistryID: target.deviceRegistryID)
        #expect(a.drawableID != b.drawableID && target.outstandingPresentationCount == 2)
        #expect(throws: MetalContractError.presentationTargetBusy) {
            try target.acquire(semantic: secondSemantic, expectedDeviceRegistryID: target.deviceRegistryID)
        }
        #expect(throws: MetalContractError.presentationTargetBusy) { try target.resize(to: viewport) }
        try target.finish(drawableID: a.drawableID)
        #expect(target.outstandingPresentationCount == 1)
        #expect(throws: MetalContractError.drawableLeaseMismatch) { try target.finish(drawableID: a.drawableID) }
        #expect(throws: MetalContractError.presentationTargetBusy) { try target.resize(to: viewport) }
        target.invalidate()
        #expect(throws: MetalContractError.presentationTargetInactive) {
            try target.acquire(semantic: firstSemantic, expectedDeviceRegistryID: target.deviceRegistryID)
        }
        try target.finish(drawableID: b.drawableID)
        try target.resize(to: viewport)
        #expect(target.outstandingPresentationCount == 0)
        await f.authority.invalidatePresentationPipeline()
    }

    @Test("capacity two refuses volume history before allocation while preserving scalar-only scope")
    @MainActor
    func volumeScopeRefusal() async throws {
        let f = try Fixture()
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: f.surface,
            viewport: f.request.viewport, maximumInFlightPresentations: 2, minimumPresentationDuration: .init(nanoseconds: 16_666_667))
        let executor = try MetalVolumeExecutor()
        func opaque(_ name: String) throws -> VoxeliaOpaqueIdentity {
            try .init(domain: .init("voxelia.tests.pipeline-volume.\(name).v1"), canonicalPayload: [1])
        }
        let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
            budget: .init(maximumResidentBytes: 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
        let ticket = try await f.gate.submit(workloadIdentity: f.request.contentIdentity)
        let scheduled = try ScheduledRenderRequest(ticket: ticket, request: f.request)
        let reservation = try ResourceReservationIdentity(opaqueIdentity: opaque("frame"))
        await #expect(throws: RenderingContractError.invalidPresentationCapacity) {
            try await executor.executePresentation(scheduled: scheduled, executionGate: f.gate,
                presentationAuthority: f.authority, target: target, ledger: ledger, reservationIdentity: reservation)
        }
        #expect(await ledger.snapshot().lifetimeReservationCount == 0)
        let resident = try await residency.publish(f.request.scene.volume)
        let before = await ledger.snapshot()
        await #expect(throws: RenderingContractError.invalidPresentationCapacity) {
            try await executor.executeResidentPresentation(scheduled: scheduled, residentVolume: resident,
                residency: residency, executionGate: f.gate, presentationAuthority: f.authority,
                target: target, ledger: ledger, reservationIdentity: reservation)
        }
        #expect(await ledger.snapshot().lifetimeReservationCount == before.lifetimeReservationCount)
        #expect(await residency.snapshot().activeUseCount == 0)
        try await residency.close()
        #expect(await ledger.snapshot().residentBytes == 0)
        #expect(target.outstandingPresentationCount == 0)
    }
}
