// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaExecution
import VoxeliaRendering
import VoxeliaSpatial

@Suite("PH05 render execution binding")
struct PH05RenderExecutionTests {
    private func request(intent: RenderOutputIntent) throws -> RenderRequest {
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

    private func session() throws -> ExecutionSessionIdentity {
        try ExecutionSessionIdentity(
            opaqueIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.tests.ph05.render-session.v1"),
                canonicalPayload: [1]
            )
        )
    }

    @Test("scheduled request and completed result remain bound to one workload")
    func exactBinding() async throws {
        let request = try request(intent: .presentationOnly)
        let gate = LatestWinsExecutionGate(sessionIdentity: try session())
        let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
        let scheduled = try ScheduledRenderRequest(ticket: ticket, request: request)
        #expect(scheduled.ticket.workloadIdentity == scheduled.request.contentIdentity)
        guard case .completed(let permit) = try await gate.completionDecision(for: ticket) else {
            Issue.record("render work must complete")
            return
        }
        let result = try RenderResult(
            request: request,
            output: .presentationCompleted,
            accountedSamples: 1
        )
        let completed = try CompletedRenderExecution(permit: permit, result: result)
        #expect(completed.permit.ticket.workloadIdentity == completed.result.requestIdentity)
        #expect(try await gate.outputDecision(for: completed.permit) == .authorized)
    }

    @Test("render binding refuses ticket or result identity substitution")
    func substitutionRefusals() async throws {
        let first = try request(intent: .presentationOnly)
        let second = try request(intent: .offscreenReadback)
        let gate = LatestWinsExecutionGate(sessionIdentity: try session())
        let ticket = try await gate.submit(workloadIdentity: first.contentIdentity)
        #expect(throws: RenderingContractError.executionTicketWorkloadMismatch) {
            try ScheduledRenderRequest(ticket: ticket, request: second)
        }
        guard case .completed(let permit) = try await gate.completionDecision(for: ticket) else {
            Issue.record("render work must complete")
            return
        }
        let secondResult = try RenderResult(
            request: second,
            output: .offscreenReadback(
                RenderReadback(
                    viewport: second.viewport,
                    profile: second.outputProfile,
                    storage: try .init(
                        copying: [0, 0, 0, 0],
                        budget: .init(maximumBytes: 4)
                    )
                )
            ),
            accountedSamples: 1
        )
        #expect(throws: RenderingContractError.executionResultWorkloadMismatch) {
            try CompletedRenderExecution(permit: permit, result: secondResult)
        }
    }
}
