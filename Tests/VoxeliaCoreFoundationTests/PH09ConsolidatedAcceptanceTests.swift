// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH09 consolidated Core acceptance")
struct PH09ConsolidatedAcceptanceTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func request() throws -> RenderRequest {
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
        scalar: 255,
        value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
      ),
    ])
    return try RenderRequest(
      scene: RenderScene(
        volume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [127]),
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
      outputIntent: .presentationOnly
    )
  }

  @Test("accepted and post-PH12 refusal identities remain unique and closed")
  func refusalRegistryClosure() {
    let rows = [
      VoxeliaRefusalRegistry.all,
      StorageRefusalRegistry.all,
      ExecutionRefusalRegistry.all,
      ImagingRefusalRegistry.all,
      GeometryRefusalRegistry.all,
      CPURefusalRegistry.all,
      RenderingRefusalRegistry.all,
      MetalRefusalRegistry.all,
    ].flatMap { $0 }
    #expect(rows.count == 193)
    #expect(Set(rows.map(\.code)).count == rows.count)
  }

  @Test("identity volume rendering execution and presentation compose")
  func crossPhaseTransaction() async throws {
    let renderRequest = try request()
    let session = try ExecutionSessionIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph09.session.v1", 1)
    )
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let ticket = try await gate.submit(workloadIdentity: renderRequest.contentIdentity)
    let scheduled = try ScheduledRenderRequest(ticket: ticket, request: renderRequest)
    guard case .completed(let completionPermit) = try await gate.completionDecision(for: ticket)
    else {
      Issue.record("current synthetic request must complete")
      return
    }
    let result = try RenderResult(
      request: renderRequest,
      output: .presentationCompleted,
      accountedSamples: 1
    )
    let completion = try CompletedRenderExecution(
      permit: completionPermit,
      result: result
    )
    #expect(scheduled.request.contentIdentity == completion.result.requestIdentity)
    #expect(try await gate.outputDecision(for: completionPermit) == .authorized)

    let authorityIdentity = try RenderPresentationAuthorityIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph09.presentation-authority.v1", 1)
    )
    let surfaceIdentity = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph09.presentation-surface.v1", 1)
    )
    let authority = try RenderPresentationAuthority(
      authorityIdentity: authorityIdentity,
      surfaceIdentity: surfaceIdentity,
      sessionIdentity: session,
      capacity: 2
    )
    guard
      case .admitted(let presentationPermit) =
        try await authority.admit(completion, on: surfaceIdentity)
    else {
      Issue.record("current completed request must be admitted")
      return
    }
    guard
      case .recorded(let observation) = try await authority.recordPresented(
        presentationPermit,
        at: RenderPresentedInstant(nanoseconds: 30)
      )
    else {
      Issue.record("admitted request must record exactly once")
      return
    }
    #expect(observation.renderResultIdentity == result.contentIdentity)
    #expect(observation.generation == ticket.generation)
  }

  @Test("resource teardown and descriptive performance remain closed")
  func performanceAndResourceClosure() async throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 64,
      allocationGranularityBytes: 16
    )
    let ledger = BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.ph09.ledger.v1", 1)
      ),
      budget: budget
    )
    let permit = try await ledger.reserve(
      ResourceReservationIdentity(
        opaqueIdentity: opaque("voxelia.tests.ph09.reservation.v1", 1)
      ),
      requestedBytes: 17
    )
    try await ledger.release(permit)
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)

    let session = try ExecutionSessionIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph09.performance-session.v1", 1)
    )
    let samples = try (1...3).map { generation in
      let start = UInt64(generation * 100)
      return try RenderPerformanceSample(
        sessionIdentity: session,
        generation: ExecutionGeneration(UInt64(generation)),
        submittedInstant: RenderObservationInstant(nanoseconds: start),
        completedInstant: RenderObservationInstant(nanoseconds: start + 10),
        presentedInstant: RenderObservationInstant(nanoseconds: start + 20)
      )
    }
    let run = try RenderPerformanceRun.analyze(samples, minimumSampleCount: 3)
    #expect(run.execution.p99.nanoseconds == 10)
    #expect(run.firstVisible.p99.nanoseconds == 20)
  }
}
