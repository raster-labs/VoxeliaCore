// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering

@Suite("Common Metal frame presentation transaction")
struct MetalFramePresentationTests {
  @Test("superseded and closed plane completions stop before drawable acquisition")
  @MainActor
  func suppressedBeforeTarget() async throws {
    let request = try plane()
    let fixture = try fixture(request)
    let result = try ScalarPlaneExecutionResult(
      request: request, output: .presentationCompleted, accountedSamples: 1)
    let first = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    let next = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    let decision = try await invoke(fixture, first, .scalarPlane(result))
    guard case .executionSuppressed(.superseded) = decision else {
      Issue.record("stale frame reached an inactive drawable target")
      return
    }
    _ = await fixture.gate.close()
    guard case .executionSuppressed(.sessionClosed) = try await invoke(
      fixture, next, .scalarPlane(result)) else {
      Issue.record("closed frame reached an inactive drawable target")
      return
    }
    #expect(await fixture.authority.snapshot().recordedTotal == 0)
  }

  @Test("a substituted result and actual offscreen readback cannot enter the drawable path")
  @MainActor
  func outputBindingRefusals() async throws {
    let request = try plane()
    let fixture = try fixture(request)
    let ticket = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    let other = try ScalarPlaneExecutionResult(
      request: plane(centre: 2), output: .presentationCompleted, accountedSamples: 1)
    await #expect(throws: RenderingContractError.executionResultWorkloadMismatch) {
      try await invoke(fixture, ticket, .scalarPlane(other))
    }
    let offscreen = try plane(intent: .offscreenReadback)
    let readback = try ReferenceScalarPlaneRenderer.render(
      offscreen,
      budget: .init(maximumPixelCount: 1, maximumSampleCount: 1, maximumWorkingBytes: 128))
    let next = try await fixture.gate.submit(workloadIdentity: offscreen.contentIdentity)
    await #expect(throws: RenderingContractError.presentationOutputIntentMismatch) {
      try await invoke(fixture, next, .scalarPlane(readback.executionResult))
    }
    #expect(await fixture.authority.snapshot().recordedTotal == 0)
  }

  @Test("a correctly bound plane result reaches the shared target refusal and never records presentation")
  @MainActor
  func inactiveTargetRefusal() async throws {
    let request = try plane()
    let fixture = try fixture(request)
    let ticket = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    let result = try ScalarPlaneExecutionResult(
      request: request, output: .presentationCompleted, accountedSamples: 1)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await invoke(fixture, ticket, .scalarPlane(result))
    }
    #expect(await fixture.authority.snapshot().recordedTotal == 0)
    // No outstanding drawable can remain after the refusal.
    try fixture.target.resize(to: request.viewport)
  }

  private struct Fixture {
    let executor: MetalVolumeExecutor
    let gate: LatestWinsExecutionGate
    let authority: RenderPresentationAuthority
    let target: MetalLayerPresentationTarget
    let frame: MetalVolumeExecutor.PreparedPresentationFrame
  }

  @MainActor
  private func fixture(_ request: ScalarPlaneRenderRequest) throws -> Fixture {
    let executor = try MetalVolumeExecutor()
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 160, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(), surfaceIdentity: surface,
      viewport: request.viewport, device: device)
    target.setActive(false)
    // This placeholder is never submitted to a GPU. These tests prove the
    // admission/refusal transaction only; existing physical volume witnesses
    // exercise presentation. No plane compute or on-glass claim follows.
    let frame = try MetalVolumeExecutor.PreparedPresentationFrame(
      outputBuffer: buffer, countBuffer: buffer, vectorBuffer: buffer,
      cpuEncodingDuration: .init(nanoseconds: 1), gpuRenderDuration: .init(nanoseconds: 1),
      actualAllocatedBytes: UInt64(buffer.allocatedSize))
    return try Fixture(
      executor: executor, gate: .init(sessionIdentity: session),
      authority: .init(
        authorityIdentity: .init(opaqueIdentity: opaque("authority")),
        surfaceIdentity: surface, sessionIdentity: session, capacity: 8),
      target: target, frame: frame)
  }

  @MainActor
  private func invoke(
    _ fixture: Fixture, _ ticket: ExecutionTicket, _ result: RenderExecutionResult
  ) async throws -> MetalFramePresentationDecision {
    try await unsafe fixture.executor.presentCompletedFrame(
      ticket: ticket, result: result, frame: fixture.frame,
      executionGate: fixture.gate, presentationAuthority: fixture.authority,
      target: fixture.target, targetDescriptor: fixture.target.descriptor)
  }

  private func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.common-presentation.\(suffix).v1"), canonicalPayload: [1])
  }

  private func plane(
    centre: Double = 0.5, intent: RenderOutputIntent = .presentationOnly
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: .init(
        field: .init(sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])),
        grid: .init(
          frame: .init(
            origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
          columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1),
        depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
        interpolation: .nearest, values: .stored, reduction: .mean),
      displayMapping: .window(.init(centre: centre, width: 1, function: .linearExact)),
      mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: intent)
  }
}
