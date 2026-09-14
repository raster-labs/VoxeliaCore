// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Unified render workload execution binding")
struct RenderWorkloadExecutionTests {
  @Test("actual plane readback enters common completion but never presentation admission")
  func referenceRemainsOffscreen() async throws {
    let request = try plane(.offscreenReadback)
    let gate = LatestWinsExecutionGate(sessionIdentity: try session())
    let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
    let scheduled = try ScheduledScalarPlaneRequest(ticket: ticket, request: request)
    let rendered = try ReferenceScalarPlaneRenderer.render(
      scheduled.request,
      budget: .init(maximumPixelCount: 1, maximumSampleCount: 1, maximumWorkingBytes: 128))
    let completion = try CompletedRenderExecution(
      permit: await permit(gate, ticket), result: rendered.executionResult)
    guard case .scalarPlane(let result) = completion.result else {
      Issue.record("plane completion lost its workload type")
      return
    }
    #expect(result.requestIdentity == request.contentIdentity)
    #expect(result.sourceFieldIdentity == request.sampling.field.fieldIdentity)
    #expect(result.samplingIdentity == request.sampling.contentIdentity)
    #expect(result.mappingIdentity == request.mapping.contentIdentity)
    #expect(result.output == .offscreenReadback(rendered.readback))
    #expect(try await gate.outputDecision(for: completion.permit) == .authorized)
    let authority = try authority()
    await #expect(throws: RenderingContractError.presentationOutputIntentMismatch) {
      try await authority.admit(completion, on: surface())
    }
    #expect(throws: ScalarPlaneContractError.unsupportedReferenceOutput) {
      try ReferenceScalarPlaneRenderer.render(
        plane(.presentationOnly),
        budget: .init(maximumPixelCount: 1, maximumSampleCount: 1, maximumWorkingBytes: 128))
    }
  }

  @Test(
    "volume and plane workloads share latest-wins and surface admission without scene substitution")
  func mixedWorkloadAuthority() async throws {
    let gate = LatestWinsExecutionGate(sessionIdentity: try session())
    let authority = try authority()
    let volume = try volume()
    let volumeTicket = try await gate.submit(workloadIdentity: volume.contentIdentity)
    let scheduled = try ScheduledRenderRequest(ticket: volumeTicket, request: volume)
    let oldResult = try RenderResult(
      request: scheduled.request, output: .presentationCompleted, accountedSamples: 1)
    let oldCompletion = try CompletedRenderExecution(
      permit: await permit(gate, volumeTicket), result: oldResult)
    #expect(oldCompletion.result == .volume(oldResult))
    #expect(oldCompletion.result.contentIdentity == oldResult.contentIdentity)
    guard case .admitted(let oldPermit) = try await authority.admit(oldCompletion, on: surface())
    else {
      Issue.record("volume permit missing")
      return
    }
    let plane = try plane(.presentationOnly)
    #expect(throws: RenderingContractError.executionTicketWorkloadMismatch) {
      try ScheduledScalarPlaneRequest(ticket: volumeTicket, request: plane)
    }
    let planeTicket = try await gate.submit(workloadIdentity: plane.contentIdentity)
    let planeScheduled = try ScheduledScalarPlaneRequest(ticket: planeTicket, request: plane)
    let planeResult = try ScalarPlaneExecutionResult(
      request: planeScheduled.request,
      output: .presentationCompleted, accountedSamples: 1)
    #expect(throws: RenderingContractError.executionResultWorkloadMismatch) {
      try CompletedRenderExecution(permit: oldCompletion.permit, result: planeResult)
    }
    let completion = try CompletedRenderExecution(
      permit: await permit(gate, planeTicket), result: planeResult)
    guard case .admitted(let newPermit) = try await authority.admit(completion, on: surface())
    else {
      Issue.record("plane permit missing")
      return
    }
    #expect(try await gate.outputDecision(for: oldCompletion.permit) == .suppressed(.superseded))
    #expect(
      try await authority.recordPresented(oldPermit, at: .init(nanoseconds: 1))
        == .suppressed(
          .superseded(generation: volumeTicket.generation, newest: planeTicket.generation)))
    let lease = try RenderPresentationTargetLeaseDescriptor(
      target: .init(
        surfaceIdentity: surface(), viewport: plane.viewport, outputProfile: plane.outputProfile),
      permit: newPermit)
    #expect(lease.requestIdentity == plane.contentIdentity)
    #expect(lease.resultIdentity == planeResult.contentIdentity)
    // The marker above is synthetic executor completion. No frame is recorded
    // on glass and no backend/direct-presentation execution is claimed here.
    #expect(await authority.snapshot().recordedTotal == 0)
  }

  @Test("plane result uses the common sample, output intent, extent and encoding refusals")
  func outputProofRefusals() throws {
    let request = try plane(.offscreenReadback)
    let correct = try readback(columns: 1, profile: .displayPremultipliedRGBA8)
    #expect(throws: RenderingContractError.accountedSamplesExceeded(required: 2, maximum: 1)) {
      try ScalarPlaneExecutionResult(
        request: request, output: .offscreenReadback(correct), accountedSamples: 2)
    }
    #expect(throws: RenderingContractError.outputIntentMismatch) {
      try ScalarPlaneExecutionResult(
        request: request, output: .presentationCompleted, accountedSamples: 1)
    }
    #expect(throws: RenderingContractError.readbackViewportMismatch) {
      try ScalarPlaneExecutionResult(
        request: request,
        output: .offscreenReadback(readback(columns: 2, profile: .displayPremultipliedRGBA8)),
        accountedSamples: 1)
    }
    #expect(throws: RenderingContractError.readbackProfileMismatch) {
      try ScalarPlaneExecutionResult(
        request: request,
        output: .offscreenReadback(readback(columns: 1, profile: .linearPremultipliedRGBA64)),
        accountedSamples: 1)
    }
  }

  @Test("cancelled plane generations cannot complete or escape a closed shared gate")
  func cancellationAndClose() async throws {
    let gate = LatestWinsExecutionGate(sessionIdentity: try session())
    let request = try plane(.presentationOnly)
    let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
    _ = try ScheduledScalarPlaneRequest(ticket: ticket, request: request)
    #expect(await gate.cancelCurrent()?.ticket == ticket)
    #expect(try await gate.completionDecision(for: ticket) == .suppressed(.explicitlyCancelled))
    let next = try await gate.submit(workloadIdentity: request.contentIdentity)
    #expect(await gate.close()?.ticket == next)
    #expect(try await gate.completionDecision(for: next) == .suppressed(.sessionClosed))
  }

  private func plane(_ intent: RenderOutputIntent) throws -> ScalarPlaneRenderRequest {
    let sampling = try ScalarGridSamplingRequest(
      field: .init(sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])),
      grid: .init(
        frame: .init(
          origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
          yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
        columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .nearest,
      values: .stored, reduction: .mean)
    return try ScalarPlaneRenderRequest(
      sampling: sampling,
      displayMapping: .window(.init(centre: 0.5, width: 1, function: .linearExact)),
      mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: intent)
  }

  private func volume() throws -> RenderRequest {
    try .init(
      scene: .init(
        volume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [1]),
        camera: .init(
          nearPlaneOrigin: .init(x: 0, y: 0, z: 0), columnDirection: .init(x: 1, y: 0, z: 0),
          rowDirection: .init(x: 0, y: 1, z: 0), viewDirection: .init(x: 0, y: 0, z: 1),
          columnSpacing: 1, rowSpacing: 1, depth: 1),
        transferFunction: .init(controlPoints: [
          .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
          .init(scalar: 1, value: .init(red: 1, green: 1, blue: 1, opacity: 1)),
        ]),
        background: .init(red: 0, green: 0, blue: 0, opacity: 0)),
      viewport: .init(columns: 1, rows: 1),
      quality: .init(
        sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 1,
        maximumSamplesPerRay: 1, maximumTotalSamples: 1),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
  }

  private func readback(columns: Int, profile: RenderOutputProfile) throws -> RenderReadback {
    let count = columns * profile.bytesPerPixel
    return try .init(
      viewport: .init(columns: columns, rows: 1), profile: profile,
      storage: .init(
        copying: [UInt8](repeating: 0, count: count), budget: .init(maximumBytes: count)))
  }
  private func identity(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    .init(
      domain: try .init("voxelia.tests.unified-execution." + suffix + ".v1"), canonicalPayload: [1])
  }
  private func session() throws -> ExecutionSessionIdentity {
    try .init(opaqueIdentity: identity("session"))
  }
  private func surface() throws -> RenderPresentationSurfaceIdentity {
    try .init(opaqueIdentity: identity("surface"))
  }
  private func authority() throws -> RenderPresentationAuthority {
    try .init(
      authorityIdentity: .init(opaqueIdentity: identity("authority")),
      surfaceIdentity: surface(), sessionIdentity: session(), capacity: 4)
  }
  private func permit(_ gate: LatestWinsExecutionGate, _ ticket: ExecutionTicket) async throws
    -> ExecutionCompletionPermit
  {
    guard case .completed(let permit) = try await gate.completionDecision(for: ticket) else {
      throw RenderingContractError.presentationPermitMismatch
    }
    return permit
  }
}
