// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage

@Suite("Display opportunities never supply presentation evidence", .serialized)
@MainActor
struct MetalPresentationOpportunityEvidenceTests {
  private actor Counter {
    var count = 0
    func increment() { count += 1 }
  }

  @Test("an immediate host opportunity preserves strict and scheduled evidence",
    arguments: [RenderPresentationEvidence.onGlass, .scheduled])
  func unhosted(_ evidence: RenderPresentationEvidence) async throws {
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 2),
      values: [0, 32, 64, 96, 128, 160, 192, 255])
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
    let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
    let handle = try await residency.publish(volume)
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let clockCalls = Counter()
    let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: surface,
      viewport: request.viewport, initialPresentationOpportunity: { await clockCalls.increment() })
    let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: opaque("authority")),
      surfaceIdentity: surface, sessionIdentity: session, capacity: 8)
    let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
    let task = Task { @MainActor in
      try await executor.executeResidentPresentation(scheduled: .init(ticket: ticket, request: request),
        residentVolume: handle, residency: residency, executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: opaque("frame")), evidence: evidence)
    }
    if evidence == .onGlass {
      await #expect(throws: MetalContractError.presentationTimeout) { try await task.value }
      #expect(await authority.snapshot().recordedTotal == 0)
      #expect(await clockCalls.count == 1)
    } else {
      guard case .presented(let observation) = try await task.value else {
        Issue.record("Explicit scheduled execution was suppressed")
        return
      }
      #expect(observation.presented.evidence == .scheduled)
      #expect(await authority.snapshot().recordedTotal == 1)
      #expect(await clockCalls.count == 0)
    }
    #expect(await authority.snapshot().committedGeneration == nil)
    #expect(await residency.snapshot().activeUseCount == 0)
    _ = await gate.close()
    target.invalidate()
    try await residency.close()
    let resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0)
    #expect(resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    #expect(await residency.snapshot().livePhysicalAllocationCount == 0)
  }

  private func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.opportunity-evidence.\(suffix).v1"), canonicalPayload: [1])
  }
}
