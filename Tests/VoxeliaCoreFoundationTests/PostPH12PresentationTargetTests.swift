// SPDX-License-Identifier: MIT

import Testing
#if os(macOS)
import AppKit
#endif
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Post-PH12 direct-presentation target contract", .serialized)
struct PostPH12PresentationTargetTests {
    @Test("standalone buffer reservations round each allocation independently")
    func standaloneBufferReservationRounding() throws {
        let granularity: UInt64 = 16 * 1_024
        #expect(
            try MetalVolumeExecutor.roundedAllocationBytes(
                1,
                granularity: granularity
            ) == granularity
        )
        #expect(
            try MetalVolumeExecutor.roundedAllocationBytes(
                granularity,
                granularity: granularity
            ) == granularity
        )
        #expect(
            try MetalVolumeExecutor.roundedAllocationBytes(
                granularity + 1,
                granularity: granularity
            ) == 2 * granularity
        )
        #expect(throws: MetalContractError.resourceSizeOverflow) {
            try MetalVolumeExecutor.roundedAllocationBytes(0, granularity: granularity)
        }
        #expect(throws: MetalContractError.resourceSizeOverflow) {
            try MetalVolumeExecutor.roundedAllocationBytes(UInt64.max, granularity: granularity)
        }
    }

    private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: [byte]
        )
    }

    private func surface(_ byte: UInt8 = 1) throws -> RenderPresentationSurfaceIdentity {
        try RenderPresentationSurfaceIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.surface.v1", byte)
        )
    }

    private func request(
        viewport suppliedViewport: RenderViewport? = nil,
        profile: RenderOutputProfile = .displayPremultipliedRGBA8,
        intent: RenderOutputIntent = .presentationOnly
    ) throws -> RenderRequest {
        let viewport = try suppliedViewport ?? RenderViewport(columns: 2, rows: 2)
        let camera = try ParallelRenderCamera(
            nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: 0),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
            rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
            columnSpacing: 1,
            rowSpacing: 1,
            depth: 1
        )
        let transfer = try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(
                scalar: 0,
                value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            RenderTransferControlPoint(
                scalar: 1,
                value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
            ),
        ])
        return try RenderRequest(
            scene: RenderScene(
                volume: PH03Fixture.volume(dimensions: (2, 2, 2), values: Array(repeating: 1, count: 8)),
                camera: camera,
                transferFunction: transfer,
                background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            viewport: viewport,
            quality: RenderQualityCommitment(
                sampleStepLength: 1,
                referenceSampleLength: 1,
                maximumPixelCount: UInt64(viewport.pixelCount),
                maximumSamplesPerRay: 1,
                maximumTotalSamples: UInt64(viewport.pixelCount)
            ),
            outputProfile: profile,
            outputIntent: intent
        )
    }

    private struct DirectFixture {
        let request: RenderRequest
        let scheduled: ScheduledRenderRequest
        let gate: LatestWinsExecutionGate
        let authority: RenderPresentationAuthority
        let target: MetalLayerPresentationTarget
        let ledger: BoundedResourceLedger
        let reservationIdentity: ResourceReservationIdentity
    }

    @MainActor
    private func directFixture(
        request: RenderRequest,
        identityByte: UInt8
    ) async throws -> DirectFixture {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalContractError.deviceUnavailable
        }
        let session = try ExecutionSessionIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.fixture-session.v1", identityByte)
        )
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        let scheduled = try ScheduledRenderRequest(ticket: ticket, request: request)
        let surfaceIdentity = try surface(identityByte)
        let authority = try RenderPresentationAuthority(
            authorityIdentity: RenderPresentationAuthorityIdentity(
                opaqueIdentity: opaque(
                    "voxelia.tests.post-ph12.fixture-authority.v1",
                    identityByte
                )
            ),
            surfaceIdentity: surfaceIdentity,
            sessionIdentity: session,
            capacity: 8
        )
        let target = try MetalLayerPresentationTarget(
            layer: CAMetalLayer(),
            surfaceIdentity: surfaceIdentity,
            viewport: request.viewport,
            device: device
        )
        let ledger = BoundedResourceLedger(
            ledgerIdentity: try ResourceLedgerIdentity(
                opaqueIdentity: opaque(
                    "voxelia.tests.post-ph12.fixture-ledger.v1",
                    identityByte
                )
            ),
            budget: try ResourceBudget(
                maximumResidentBytes: 16 * 1_024 * 1_024,
                allocationGranularityBytes: 16 * 1_024
            )
        )
        return try DirectFixture(
            request: request,
            scheduled: scheduled,
            gate: gate,
            authority: authority,
            target: target,
            ledger: ledger,
            reservationIdentity: ResourceReservationIdentity(
                opaqueIdentity: opaque(
                    "voxelia.tests.post-ph12.fixture-reservation.v1",
                    identityByte
                )
            )
        )
    }

    private func completedPresentation(
        request: RenderRequest,
        gate: LatestWinsExecutionGate
    ) async throws -> CompletedRenderExecution {
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        guard case .completed(let permit) = try await gate.completionDecision(for: ticket) else {
            throw RenderingContractError.presentationPermitMismatch
        }
        return try CompletedRenderExecution(
            permit: permit,
            result: RenderResult(
                request: request,
                output: .presentationCompleted,
                accountedSamples: request.maximumAdmittedSamples
            )
        )
    }

    private func admittedPermit(
        request: RenderRequest,
        surfaceIdentity: RenderPresentationSurfaceIdentity
    ) async throws -> RenderPresentationPermit {
        let session = try ExecutionSessionIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.session.v1", 1)
        )
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        guard case .completed(let completionPermit) = try await gate.completionDecision(for: ticket)
        else {
            throw RenderingContractError.presentationPermitMismatch
        }
        let output: RenderOutput
        switch request.outputIntent {
        case .presentationOnly:
            output = .presentationCompleted
        case .offscreenReadback, .presentationAndReadback:
            let storage = try ImmutableByteStorage(
                copying: Array(repeating: 0, count: request.viewport.pixelCount * request.outputProfile.bytesPerPixel),
                budget: try ByteStorageBudget(
                    maximumBytes: request.viewport.pixelCount * request.outputProfile.bytesPerPixel
                )
            )
            let readback = try RenderReadback(
                viewport: request.viewport,
                profile: request.outputProfile,
                storage: storage
            )
            output = request.outputIntent == .offscreenReadback
                ? .offscreenReadback(readback)
                : .presentationAndReadback(readback)
        }
        let completion = try CompletedRenderExecution(
            permit: completionPermit,
            result: RenderResult(
                request: request,
                output: output,
                accountedSamples: request.maximumAdmittedSamples
            )
        )
        let authority = try RenderPresentationAuthority(
            authorityIdentity: RenderPresentationAuthorityIdentity(
                opaqueIdentity: opaque("voxelia.tests.post-ph12.authority.v1", 1)
            ),
            surfaceIdentity: surfaceIdentity,
            sessionIdentity: session,
            capacity: 8
        )
        guard case .admitted(let permit) = try await authority.admit(
            completion,
            on: surfaceIdentity
        ) else {
            throw RenderingContractError.presentationPermitMismatch
        }
        return permit
    }

    @Test("lease binds exact surface viewport profile generation and result")
    func exactLeaseBinding() async throws {
        let surfaceIdentity = try surface()
        let exactRequest = try request()
        let target = try RenderPresentationTargetDescriptor(
            surfaceIdentity: surfaceIdentity,
            viewport: exactRequest.viewport,
            outputProfile: exactRequest.outputProfile
        )
        let permit = try await admittedPermit(
            request: exactRequest,
            surfaceIdentity: surfaceIdentity
        )
        let lease = try RenderPresentationTargetLeaseDescriptor(
            target: target,
            permit: permit
        )
        #expect(lease.generation.rawValue == 1)
        #expect(lease.requestIdentity == exactRequest.contentIdentity)
        #expect(lease.resultIdentity == permit.completion.result.contentIdentity)
        #expect(
            try RenderPresentationTargetLeaseDescriptor(target: target, permit: permit)
                == lease
        )
    }

    @Test("surface viewport profile and readback substitutions fail closed")
    func leaseRefusals() async throws {
        let exactSurface = try surface()
        let exactRequest = try request()
        let permit = try await admittedPermit(
            request: exactRequest,
            surfaceIdentity: exactSurface
        )

        #expect(throws: RenderingContractError.presentationSurfaceMismatch) {
            try RenderPresentationTargetLeaseDescriptor(
                target: RenderPresentationTargetDescriptor(
                    surfaceIdentity: surface(2),
                    viewport: exactRequest.viewport,
                    outputProfile: exactRequest.outputProfile
                ),
                permit: permit
            )
        }
        #expect(throws: RenderingContractError.presentationTargetViewportMismatch) {
            try RenderPresentationTargetLeaseDescriptor(
                target: RenderPresentationTargetDescriptor(
                    surfaceIdentity: exactSurface,
                    viewport: RenderViewport(columns: 1, rows: 1),
                    outputProfile: exactRequest.outputProfile
                ),
                permit: permit
            )
        }
        #expect(throws: RenderingContractError.presentationTargetProfileMismatch) {
            try RenderPresentationTargetLeaseDescriptor(
                target: RenderPresentationTargetDescriptor(
                    surfaceIdentity: exactSurface,
                    viewport: exactRequest.viewport,
                    outputProfile: .linearPremultipliedRGBA64
                ),
                permit: permit
            )
        }

        let combined = try request(intent: .presentationAndReadback)
        let combinedPermit = try await admittedPermit(
            request: combined,
            surfaceIdentity: exactSurface
        )
        #expect(throws: RenderingContractError.presentationTargetRequiresPresentationOnly) {
            try RenderPresentationTargetLeaseDescriptor(
                target: RenderPresentationTargetDescriptor(
                    surfaceIdentity: exactSurface,
                    viewport: combined.viewport,
                    outputProfile: combined.outputProfile
                ),
                permit: combinedPermit
            )
        }
    }

    @Test("new refusals append without renumbering accepted identities")
    func refusalRegistryAppendOnly() {
        #expect(RenderingRefusalRegistry.all.count == 53)
        #expect(
            RenderingRefusalRegistry.identity(for: .presentationTargetViewportMismatch).code
                == "VOX-REN-046"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .presentationTargetProfileMismatch).code
                == "VOX-REN-047"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .presentationTargetRequiresPresentationOnly).code
                == "VOX-REN-048"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .presentationAlreadyCommitted).code
                == "VOX-REN-049"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .presentationCommitMismatch).code
                == "VOX-REN-050"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .invalidHeadlightPolicy).code
                == "VOX-REN-051"
        )
        #expect(
            RenderingRefusalRegistry.identity(for: .invalidPresentationReconstruction).code
                == "VOX-REN-052"
        )
        #expect(
            RenderingRefusalRegistry.identity(
                for: .presentationReconstructionRequiresPresentationOnly
            ).code == "VOX-REN-053"
        )
    }

    @Test("a committed callback remains truthful across a newer admission")
    func committedPresentationLifecycle() async throws {
        let exactRequest = try request()
        let session = try ExecutionSessionIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.commit-session.v1", 1)
        )
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let surfaceIdentity = try surface(31)
        let authority = try RenderPresentationAuthority(
            authorityIdentity: RenderPresentationAuthorityIdentity(
                opaqueIdentity: opaque("voxelia.tests.post-ph12.commit-authority.v1", 1)
            ),
            surfaceIdentity: surfaceIdentity,
            sessionIdentity: session,
            capacity: 8
        )
        let firstCompletion = try await completedPresentation(
            request: exactRequest,
            gate: gate
        )
        guard case .admitted(let firstPermit) = try await authority.admit(
            firstCompletion,
            on: surfaceIdentity
        ) else {
            Issue.record("The first exact completion was suppressed")
            return
        }
        guard case .committed = try await authority.commitForPresentation(firstPermit) else {
            Issue.record("The newest permit was not committed")
            return
        }
        await #expect(throws: RenderingContractError.presentationAlreadyCommitted) {
            try await authority.commitForPresentation(firstPermit)
        }

        let secondCompletion = try await completedPresentation(
            request: exactRequest,
            gate: gate
        )
        guard case .admitted(let secondPermit) = try await authority.admit(
            secondCompletion,
            on: surfaceIdentity
        ) else {
            Issue.record("The newer exact completion was suppressed")
            return
        }
        guard case .recorded(let firstObservation) = try await authority.recordPresented(
            firstPermit,
            at: RenderPresentedInstant(nanoseconds: 100)
        ) else {
            Issue.record("The already committed physical callback was suppressed")
            return
        }
        #expect(firstObservation.generation == firstCompletion.permit.ticket.generation)
        guard case .suppressed(.superseded) = try await authority.commitForPresentation(firstPermit)
        else {
            Issue.record("The stale first permit was not suppressed")
            return
        }
        guard case .committed = try await authority.commitForPresentation(secondPermit) else {
            Issue.record("The newest second permit was not committed")
            return
        }
        await #expect(throws: RenderingContractError.presentationCommitMismatch) {
            try await authority.abandonPresentationCommit(firstPermit)
        }
        try await authority.abandonPresentationCommit(secondPermit)
        let snapshot = await authority.snapshot()
        #expect(snapshot.committedGeneration == nil)
        #expect(snapshot.newestAdmittedGeneration == secondCompletion.permit.ticket.generation)
        #expect(snapshot.recordedTotal == 1)
    }

    @MainActor
    @Test("cancelled and stale generations suppress before resource admission")
    func preAdmissionSuppression() async throws {
        let exactRequest = try request()
        let cancelled = try await directFixture(request: exactRequest, identityByte: 41)
        _ = await cancelled.gate.cancelCurrent()
        let executor = try MetalVolumeExecutor()
        let cancelledDecision = try await executor.executePresentation(
            scheduled: cancelled.scheduled,
            executionGate: cancelled.gate,
            presentationAuthority: cancelled.authority,
            target: cancelled.target,
            ledger: cancelled.ledger,
            reservationIdentity: cancelled.reservationIdentity
        )
        guard case .executionSuppressed(.explicitlyCancelled) = cancelledDecision else {
            Issue.record("The explicitly cancelled generation was not suppressed")
            return
        }
        #expect((await cancelled.ledger.snapshot()).residentBytes == 0)

        let stale = try await directFixture(request: exactRequest, identityByte: 42)
        _ = try await stale.gate.submit(workloadIdentity: exactRequest.contentIdentity)
        let staleDecision = try await executor.executePresentation(
            scheduled: stale.scheduled,
            executionGate: stale.gate,
            presentationAuthority: stale.authority,
            target: stale.target,
            ledger: stale.ledger,
            reservationIdentity: stale.reservationIdentity
        )
        guard case .executionSuppressed(.superseded) = staleDecision else {
            Issue.record("The stale generation was not suppressed")
            return
        }
        let staleResources = await stale.ledger.snapshot()
        #expect(staleResources.activeReservationCount == 0)
        #expect(staleResources.residentBytes == 0)
    }

    @MainActor
    @Test("direct presentation refuses wrong intent and profile before allocation")
    func directOutputBoundary() async throws {
        let executor = try MetalVolumeExecutor()
        let offscreen = try await directFixture(
            request: request(
                profile: .linearPremultipliedRGBA64,
                intent: .offscreenReadback
            ),
            identityByte: 43
        )
        await #expect(throws: MetalContractError.unsupportedOutputProfile) {
            try await executor.executePresentation(
                scheduled: offscreen.scheduled,
                executionGate: offscreen.gate,
                presentationAuthority: offscreen.authority,
                target: offscreen.target,
                ledger: offscreen.ledger,
                reservationIdentity: offscreen.reservationIdentity
            )
        }
        #expect((await offscreen.ledger.snapshot()).residentBytes == 0)

        let combined = try await directFixture(
            request: request(intent: .presentationAndReadback),
            identityByte: 44
        )
        await #expect(throws: MetalContractError.unsupportedOutputIntent) {
            try await executor.executePresentation(
                scheduled: combined.scheduled,
                executionGate: combined.gate,
                presentationAuthority: combined.authority,
                target: combined.target,
                ledger: combined.ledger,
                reservationIdentity: combined.reservationIdentity
            )
        }
        #expect((await combined.ledger.snapshot()).residentBytes == 0)
    }

    @MainActor
    @Test("inactive and mismatched targets refuse after render and release resources")
    func targetLifecycleRefusals() async throws {
        let exactRequest = try request()
        let executor = try MetalVolumeExecutor()
        let inactive = try await directFixture(request: exactRequest, identityByte: 45)
        inactive.target.setActive(false)
        await #expect(throws: MetalContractError.presentationTargetInactive) {
            try await executor.executePresentation(
                scheduled: inactive.scheduled,
                executionGate: inactive.gate,
                presentationAuthority: inactive.authority,
                target: inactive.target,
                ledger: inactive.ledger,
                reservationIdentity: inactive.reservationIdentity
            )
        }
        let inactiveResources = await inactive.ledger.snapshot()
        #expect(inactiveResources.activeReservationCount == 0)
        #expect(inactiveResources.residentBytes == 0)

        let mismatchedRequest = try request(viewport: RenderViewport(columns: 1, rows: 1))
        let mismatched = try await directFixture(
            request: mismatchedRequest,
            identityByte: 46
        )
        try mismatched.target.resize(to: exactRequest.viewport)
        await #expect(throws: RenderingContractError.presentationTargetViewportMismatch) {
            try await executor.executePresentation(
                scheduled: mismatched.scheduled,
                executionGate: mismatched.gate,
                presentationAuthority: mismatched.authority,
                target: mismatched.target,
                ledger: mismatched.ledger,
                reservationIdentity: mismatched.reservationIdentity
            )
        }
        let mismatchedResources = await mismatched.ledger.snapshot()
        #expect(mismatchedResources.activeReservationCount == 0)
        #expect(mismatchedResources.residentBytes == 0)
    }

#if os(macOS)
    @MainActor
    @Test("Core presents one exact drawable or fails closed without a compositor host")
    func physicalDirectPresentation() async throws {
        let application = NSApplication.shared
        let originalPolicy = application.activationPolicy()
        _ = application.setActivationPolicy(.regular)
        application.finishLaunching()
        application.activate()
        defer { _ = application.setActivationPolicy(originalPolicy) }
        try await performPhysicalDirectPresentation()
    }

    @MainActor
    private func performPhysicalDirectPresentation() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Issue.record("A physical Metal device is required")
            return
        }
        // This non-page-aligned viewport reproduces the standalone private
        // buffer fragmentation observed by the product's coronal interaction.
        let request = try request(
            viewport: RenderViewport(columns: 228, rows: 216)
        )
        let session = try ExecutionSessionIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.direct-session.v1", 1)
        )
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        let scheduled = try ScheduledRenderRequest(ticket: ticket, request: request)
        let surfaceIdentity = try surface()
        let authority = try RenderPresentationAuthority(
            authorityIdentity: RenderPresentationAuthorityIdentity(
                opaqueIdentity: opaque("voxelia.tests.post-ph12.direct-authority.v1", 1)
            ),
            surfaceIdentity: surfaceIdentity,
            sessionIdentity: session,
            capacity: 8
        )
        let layer = CAMetalLayer()
        let target = try MetalLayerPresentationTarget(
            layer: layer,
            surfaceIdentity: surfaceIdentity,
            viewport: request.viewport,
            device: device
        )
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 228, height: 216),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        let view = NSView(frame: window.contentView?.bounds ?? .zero)
        view.wantsLayer = true
        view.layer = layer
        layer.frame = view.bounds
        layer.contentsScale = window.backingScaleFactor
        layer.displaySyncEnabled = false
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        for _ in 0..<20 where !window.occlusionState.contains(.visible) {
            try await Task.sleep(for: .milliseconds(25))
            window.displayIfNeeded()
            CATransaction.flush()
        }
        defer { window.close() }
        let ledger = BoundedResourceLedger(
            ledgerIdentity: try ResourceLedgerIdentity(
                opaqueIdentity: opaque("voxelia.tests.post-ph12.direct-ledger.v1", 1)
            ),
            budget: try ResourceBudget(
                maximumResidentBytes: 16 * 1_024 * 1_024,
                allocationGranularityBytes: 16 * 1_024
            )
        )
        let executor = try MetalVolumeExecutor()
        let reservationIdentity = try ResourceReservationIdentity(
            opaqueIdentity: opaque("voxelia.tests.post-ph12.direct-reservation.v1", 1)
        )
        let decision: MetalDirectPresentationDecision
        do {
            decision = try await executor.executePresentation(
                scheduled: scheduled,
                executionGate: gate,
                presentationAuthority: authority,
                target: target,
                ledger: ledger,
                reservationIdentity: reservationIdentity
            )
        } catch let error as MetalContractError
            where !window.occlusionState.contains(.visible)
                && (error == .presentedTimeUnavailable
                    || error == .presentationTimeout)
        {
            let presentationSnapshot = await authority.snapshot()
            #expect(presentationSnapshot.committedGeneration == nil)
            #expect(presentationSnapshot.recordedTotal == 0)
            let resourceSnapshot = await ledger.snapshot()
            #expect(resourceSnapshot.activeReservationCount == 0)
            #expect(resourceSnapshot.residentBytes == 0)
            return
        }
        guard case .presented(let observation) = decision else {
            Issue.record("The exact direct-presentation request was suppressed")
            return
        }
        #expect(observation.result.output == .presentationCompleted)
        #expect(observation.presented.generation == ticket.generation)
        #expect(observation.presented.renderResultIdentity == observation.result.contentIdentity)
        #expect(observation.gpuRenderDuration.nanoseconds > 0)
        #expect(observation.gpuPresentationDuration.nanoseconds > 0)
        #expect(observation.accountedResourceBytes >= observation.actualAllocatedBytes)
        let presentationSnapshot = await authority.snapshot()
        #expect(presentationSnapshot.committedGeneration == nil)
        #expect(presentationSnapshot.recordedTotal == 1)
        let resourceSnapshot = await ledger.snapshot()
        #expect(resourceSnapshot.activeReservationCount == 0)
        #expect(resourceSnapshot.residentBytes == 0)
    }
#endif
}
