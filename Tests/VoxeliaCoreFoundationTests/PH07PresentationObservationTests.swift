// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaExecution
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH07 presentation authority and observations")
struct PH07PresentationObservationTests {
    private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: [byte]
        )
    }

    private func session(_ byte: UInt8 = 1) throws -> ExecutionSessionIdentity {
        try ExecutionSessionIdentity(
            opaqueIdentity: opaque("voxelia.tests.ph07.session.v1", byte)
        )
    }

    private func authorityID(_ byte: UInt8 = 1) throws
        -> RenderPresentationAuthorityIdentity
    {
        try RenderPresentationAuthorityIdentity(
            opaqueIdentity: opaque("voxelia.tests.ph07.authority.v1", byte)
        )
    }

    private func surfaceID(_ byte: UInt8 = 1) throws -> RenderPresentationSurfaceIdentity {
        try RenderPresentationSurfaceIdentity(
            opaqueIdentity: opaque("voxelia.tests.ph07.surface.v1", byte)
        )
    }

    private func request(intent: RenderOutputIntent = .presentationOnly) throws -> RenderRequest {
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
                volume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [1]),
                camera: camera,
                transferFunction: transfer,
                background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            viewport: RenderViewport(columns: 1, rows: 1),
            quality: RenderQualityCommitment(
                sampleStepLength: 1,
                referenceSampleLength: 1,
                maximumPixelCount: 1,
                maximumSamplesPerRay: 1,
                maximumTotalSamples: 1
            ),
            outputProfile: .displayPremultipliedRGBA8,
            outputIntent: intent
        )
    }

    private func completion(
        gate: LatestWinsExecutionGate,
        request: RenderRequest
    ) async throws -> CompletedRenderExecution {
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        guard case .completed(let permit) = try await gate.completionDecision(for: ticket) else {
            throw RenderingContractError.presentationPermitMismatch
        }
        let output: RenderOutput
        switch request.outputIntent {
        case .presentationOnly:
            output = .presentationCompleted
        case .offscreenReadback, .presentationAndReadback:
            let readback = try RenderReadback(
                viewport: request.viewport,
                profile: request.outputProfile,
                storage: ImmutableByteStorage(
                    copying: [0, 0, 0, 0],
                    budget: ByteStorageBudget(maximumBytes: 4)
                )
            )
            output = request.outputIntent == .offscreenReadback
                ? .offscreenReadback(readback)
                : .presentationAndReadback(readback)
        }
        return try CompletedRenderExecution(
            permit: permit,
            result: RenderResult(
                request: request,
                output: output,
                accountedSamples: 1
            )
        )
    }

    private func presentationAuthority(
        session: ExecutionSessionIdentity,
        authorityByte: UInt8 = 1,
        surfaceByte: UInt8 = 1,
        capacity: Int = 32
    ) throws -> RenderPresentationAuthority {
        try RenderPresentationAuthority(
            authorityIdentity: authorityID(authorityByte),
            surfaceIdentity: surfaceID(surfaceByte),
            sessionIdentity: session,
            capacity: capacity
        )
    }

    @Test("presentation identity is explicit and capacity is bounded")
    func construction() throws {
        #expect(try authorityID() == authorityID())
        #expect(try surfaceID() == surfaceID())
        #expect(throws: RenderingContractError.invalidPresentationCapacity) {
            try RenderPresentationAuthority(
                authorityIdentity: authorityID(),
                surfaceIdentity: surfaceID(),
                sessionIdentity: session(),
                capacity: 1
            )
        }
    }

    @Test("one completed generation records one actual presented instant")
    func oneShotPresentedRecord() async throws {
        let sessionIdentity = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: sessionIdentity)
        let authority = try presentationAuthority(session: sessionIdentity)
        let completed = try await completion(gate: execution, request: request())
        guard case .admitted(let permit) = try await authority.admit(
            completed, on: surfaceID()
        ) else {
            Issue.record("completed generation was not admitted")
            return
        }
        guard case .recorded(let observation) = try await authority.recordPresented(
            permit, at: RenderPresentedInstant(nanoseconds: 10)
        ) else {
            Issue.record("admitted generation was not recorded")
            return
        }
        #expect(observation.generation.rawValue == 1)
        #expect(observation.renderResultIdentity == completed.result.contentIdentity)
        await #expect(throws: RenderingContractError.presentationAlreadyRecorded) {
            try await authority.recordPresented(
                permit, at: RenderPresentedInstant(nanoseconds: 11)
            )
        }
    }

    @Test("newer admission suppresses an older in-flight permit")
    func latestPresentationWins() async throws {
        let session = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(session: session)
        guard case .admitted(let first) = try await authority.admit(
            completion(gate: execution, request: request()), on: surfaceID()
        ), case .admitted(let second) = try await authority.admit(
            completion(gate: execution, request: request()), on: surfaceID()
        ) else {
            Issue.record("presentation permits were not admitted")
            return
        }
        #expect(
            try await authority.recordPresented(
                first, at: RenderPresentedInstant(nanoseconds: 10)
            ) == .suppressed(.superseded(generation: first.completion.permit.ticket.generation,
                                         newest: second.completion.permit.ticket.generation))
        )
    }

    @Test("raising the floor suppresses admission and in-flight recording")
    func floorSuppression() async throws {
        let session = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(session: session)
        let completed = try await completion(gate: execution, request: request())
        guard case .admitted(let permit) = try await authority.admit(completed, on: surfaceID())
        else {
            Issue.record("permit missing")
            return
        }
        await authority.raiseFloor(to: completed.permit.ticket.generation)
        #expect(
            try await authority.recordPresented(
                permit, at: RenderPresentedInstant(nanoseconds: 10)
            ) == .suppressed(.belowFloor(
                generation: completed.permit.ticket.generation,
                floor: completed.permit.ticket.generation
            ))
        )
        #expect(
            try await authority.admit(completed, on: surfaceID()) == .suppressed(.belowFloor(
                generation: completed.permit.ticket.generation,
                floor: completed.permit.ticket.generation
            ))
        )
    }

    @Test("authority surface session and instant substitutions fail closed")
    func authorityRefusals() async throws {
        let sessionIdentity = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: sessionIdentity)
        let completed = try await completion(gate: execution, request: request())
        let first = try presentationAuthority(session: sessionIdentity, authorityByte: 1)
        let foreign = try presentationAuthority(session: sessionIdentity, authorityByte: 2)
        await #expect(throws: RenderingContractError.presentationSurfaceMismatch) {
            try await first.admit(completed, on: surfaceID(2))
        }
        guard case .admitted(let permit) = try await foreign.admit(completed, on: surfaceID())
        else {
            Issue.record("foreign authority permit missing")
            return
        }
        await #expect(throws: RenderingContractError.presentationAuthorityMismatch) {
            try await first.recordPresented(permit, at: RenderPresentedInstant(nanoseconds: 10))
        }
        let wrongSession = try presentationAuthority(session: session(2))
        await #expect(throws: RenderingContractError.presentationSessionMismatch) {
            try await wrongSession.admit(completed, on: surfaceID())
        }
        let offscreen = try await completion(
            gate: execution,
            request: request(intent: .offscreenReadback)
        )
        await #expect(throws: RenderingContractError.presentationOutputIntentMismatch) {
            try await first.admit(offscreen, on: surfaceID())
        }
    }

    @Test("retained presentation observations are bounded and ordered")
    func boundedRecorder() async throws {
        let session = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(session: session, capacity: 2)
        for instant: UInt64 in [10, 20, 30] {
            let completed = try await completion(gate: execution, request: request())
            guard case .admitted(let permit) = try await authority.admit(
                completed, on: surfaceID()
            ) else {
                Issue.record("permit missing")
                return
            }
            _ = try await authority.recordPresented(
                permit, at: RenderPresentedInstant(nanoseconds: instant)
            )
        }
        let snapshot = await authority.snapshot()
        #expect(snapshot.recordedTotal == 3)
        #expect(snapshot.retainedObservations.map(\.presentedInstant.nanoseconds) == [20, 30])
    }

    @Test("non-monotonic presented callbacks are refused")
    func monotonicInstants() async throws {
        let session = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(session: session)
        for instant: UInt64 in [10, 10] {
            let completed = try await completion(gate: execution, request: request())
            guard case .admitted(let permit) = try await authority.admit(
                completed, on: surfaceID()
            ) else {
                Issue.record("permit missing")
                return
            }
            if instant == 10, (await authority.snapshot()).recordedTotal == 0 {
                _ = try await authority.recordPresented(
                    permit, at: RenderPresentedInstant(nanoseconds: instant)
                )
            } else {
                await #expect(throws: RenderingContractError.nonMonotonicPresentedInstant) {
                    try await authority.recordPresented(
                        permit, at: RenderPresentedInstant(nanoseconds: instant)
                    )
                }
            }
        }
    }

    @Test("cadence analysis uses presented instants and reports no verdict")
    func cadenceObservation() async throws {
        let session = try session()
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(session: session, capacity: 32)
        for index in 0..<17 {
            let completed = try await completion(gate: execution, request: request())
            guard case .admitted(let permit) = try await authority.admit(
                completed, on: surfaceID()
            ) else {
                Issue.record("permit missing")
                return
            }
            _ = try await authority.recordPresented(
                permit,
                at: RenderPresentedInstant(nanoseconds: UInt64(index) * 20)
            )
        }
        let run = try RenderCadenceObservation.analyze(
            await authority.snapshot().retainedObservations,
            refreshPeriod: RenderPolicyDuration(nanoseconds: 10)
        )
        #expect(run.presentedFrameCount == 17)
        #expect(run.modalRefreshMultiple == 2)
        #expect(run.modalIntervalCount == 16)
        #expect(run.differingTransitionCount == 0)
        #expect(run.medianIntervalNanoseconds == 20)
    }

    @Test("cadence refuses insufficient or mixed runs")
    func cadenceRefusals() async throws {
        #expect(throws: RenderingContractError.insufficientPresentedObservations(
            required: 17, observed: 0
        )) {
            try RenderCadenceObservation.analyze(
                [], refreshPeriod: RenderPolicyDuration(nanoseconds: 10)
            )
        }
        let first = try await oneObservation(surfaceByte: 1)
        let second = try await oneObservation(surfaceByte: 2)
        let mixed = Array(repeating: first, count: 16) + [second]
        #expect(throws: RenderingContractError.mixedPresentationObservationRun) {
            try RenderCadenceObservation.analyze(
                mixed, refreshPeriod: RenderPolicyDuration(nanoseconds: 10)
            )
        }
    }

    private func oneObservation(surfaceByte: UInt8) async throws -> RenderPresentedObservation {
        let session = try session(surfaceByte)
        let execution = LatestWinsExecutionGate(sessionIdentity: session)
        let authority = try presentationAuthority(
            session: session,
            authorityByte: surfaceByte,
            surfaceByte: surfaceByte
        )
        let completed = try await completion(gate: execution, request: request())
        guard case .admitted(let permit) = try await authority.admit(
            completed, on: surfaceID(surfaceByte)
        ), case .recorded(let observation) = try await authority.recordPresented(
            permit, at: RenderPresentedInstant(nanoseconds: 1)
        ) else {
            throw RenderingContractError.presentationPermitMismatch
        }
        return observation
    }

    @Test("presentation refusals append without renumbering")
    func refusalRegistry() {
        #expect(RenderingRefusalRegistry.all.count == 41)
        #expect(RenderingRefusalRegistry.all[30].code == "VOX-REN-031")
        #expect(RenderingRefusalRegistry.all.last?.code == "VOX-REN-041")
        #expect(Set(RenderingRefusalRegistry.all.map(\.code)).count == 41)
    }
}
