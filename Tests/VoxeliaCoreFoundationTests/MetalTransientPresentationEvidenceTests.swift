// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage

@Suite("Transient Metal presentation evidence", .serialized)
struct MetalTransientPresentationEvidenceTests {
  @Test("transient execution preserves the explicit evidence and balances late-error cleanup",
    arguments: [RenderPresentationEvidence.onGlass, .scheduled])
  @MainActor
  func transientEvidence(_ evidence: RenderPresentationEvidence) async throws {
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: Array(repeating: UInt8(255), count: 8))
    let request = try RenderRequest(scene: .init(volume: volume,
      camera: .init(nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
        columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
        viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2),
      transferFunction: .init(controlPoints: [
        .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
        .init(scalar: 255, value: .init(red: 1, green: 0.5, blue: 0.25, opacity: 0.9))]),
      background: .init(red: 0, green: 0, blue: 0, opacity: 1)),
      viewport: .init(columns: 4, rows: 4),
      quality: .init(sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 16,
        maximumSamplesPerRay: 4, maximumTotalSamples: 64),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
    let executor = try MetalVolumeExecutor()
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
      budget: .init(maximumResidentBytes: 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: surface, viewport: request.viewport)
    let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: opaque("authority")),
      surfaceIdentity: surface, sessionIdentity: session, capacity: 8)
    let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
    let task = Task { @MainActor in
      try await executor.executePresentation(scheduled: .init(ticket: ticket, request: request),
        executionGate: gate, presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: opaque("frame")), evidence: evidence)
    }
    if evidence == .onGlass {
      #if targetEnvironment(simulator)
        let expectedError = MetalContractError.presentedTimeUnavailable
      #else
        let expectedError = MetalContractError.presentationTimeout
      #endif
      await #expect(throws: expectedError) { try await task.value }
      #expect(await authority.snapshot().recordedTotal == 0)
    } else {
      let decision = try await task.value
      guard case .presented(let observation) = decision else {
        Issue.record("explicit scheduled transient frame was suppressed")
        return
      }
      #expect(observation.presented.evidence == .scheduled)
      #expect(await authority.snapshot().recordedTotal == 1)
    }
    // Resize also proves that the completed or failed drawable lease ended.
    try target.resize(to: request.viewport)
    let resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0)
    #expect(resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    _ = await gate.close()
    target.invalidate()
  }

  private func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.transient-evidence.\(suffix).v1"), canonicalPayload: [1])
  }
}
