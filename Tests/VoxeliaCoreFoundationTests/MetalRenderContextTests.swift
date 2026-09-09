// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Shared Metal context and viewport lifetime", .serialized)
@MainActor
struct MetalRenderContextTests {
  @Test("two views share sources and one view alternates volume and plane on its existing generation stream")
  func sharedViews() async throws {
    let context = try await context()
    let first = try view(context, 1)
    let second = try view(context, 2)
    let volume = try volume()
    let field = try ScalarImageField(sourceVolume: volume)
    let volumeFootprint = try await context.preflightResidentVolume(volume)
    let fieldFootprint = try await context.preflightScalarFieldFloat32(field, values: .stored)
    #expect(await context.snapshot().resources.lifetimeReservationCount == 0)
    let resident = try await context.publish(volume)
    let planeSource = try await context.publishScalarFieldFloat32(field, values: .stored)
    #expect(try await context.publishScalarFieldFloat32(field, values: .stored) == planeSource)
    #expect(await context.snapshot().resources.residentBytes == volumeFootprint.accountedBytes + fieldFootprint.accountedBytes)
    try first.selectResidentVolume(resident)
    try second.selectResidentVolume(resident)
    try await renderVolume(first, volume)
    let plan = try plane(field)
    guard case .presented(let planeResult) = try await first.submit(plane: plan,
      residentField: planeSource, maximumSampleCount: 16, presentationEvidence: .scheduled)
    else { Issue.record("scheduled plane suppressed"); return }
    #expect(planeResult.result.requestIdentity == plan.contentIdentity)
    #expect(planeResult.presented.evidence == .scheduled)
    #expect(planeResult.transientPhysicalAllocationCount == 4)
    #expect(planeResult.transientPhysicalReleaseCount == 4)
    #expect(await first.snapshot().submittedFrameTotal == 2)
    #expect(await first.snapshot().presentation.recordedTotal == 2)
    #expect(await second.snapshot().submittedFrameTotal == 0)
    let closedView = try await first.closeAndDrain()
    #expect(closedView.state == .closed)
    #expect(closedView.presentationObservers.activeCount == 0)
    #expect(!first.presentationHistory.isAllocated && !first.residentBlockRanges.isAllocated)
    #expect(closedView.resources.residentBytes > 0)
    try await renderVolume(second, volume)
    let surviving = await context.snapshot()
    #expect(surviving.registeredSessionCount == 1)
    #expect(surviving.residency.lifetimePublicationCount == 2)
    #expect(surviving.residency.lifetimeReuseCount == 3)
    #expect(surviving.residency.residentVolumeCount == 1)
    #expect(surviving.residency.residentScalarFieldCount == 1)
    #expect(surviving.residency.activeUseCount == 0)
    try await drained(context)
    #expect(await second.snapshot().state == .closed)
    #expect(!second.presentationHistory.isAllocated && !second.residentBlockRanges.isAllocated)
    let after = second.onGlassObservationsSnapshot()
    await Task.yield()
    #expect(second.onGlassObservationsSnapshot() == after)
  }

  @Test("dropped facades leave drainable caches but do not form a context ownership cycle")
  func droppedView() async throws {
    let context = try await context()
    var session: MetalRenderSession? = try view(context, 1)
    weak let witness = session
    let volume = try volume()
    let handle = try await context.publish(volume)
    try session?.selectResidentVolume(handle)
    try await renderVolume(try #require(session), volume)
    #expect(session?.presentationHistory.isAllocated == true)
    session = nil
    #expect(witness == nil)
    #expect(await context.snapshot().registeredSessionCount == 1)
    try await drained(context)
  }

  @Test("identity, surface, capacity, foreign-source and shared-source mutation refusals precede work")
  func refusals() async throws {
    let context = try await context(limit: 1)
    let session = try view(context, 1)
    #expect(throws: MetalContractError.renderContextDuplicateSession) { try view(context, 1) }
    #expect(throws: MetalContractError.renderContextSessionLimit) { try view(context, 2) }
    let foreign = try await self.context(seed: 2)
    let volume = try volume()
    let handle = try await foreign.publish(volume)
    #expect(throws: MetalContractError.residentVolumeForeignHandle) { try session.selectResidentVolume(handle) }
    await #expect(throws: MetalContractError.renderContextOwnsSources) { try await session.publish(volume) }
    await #expect(throws: MetalContractError.renderContextOwnsSources) { try await session.clearResidentVolume() }
    await #expect(throws: MetalContractError.renderContextOwnsSources) { try await session.handleMemoryPressure() }
    try await drained(foreign)
    try await drained(context)
    #expect(throws: MetalContractError.residentVolumeSessionClosed) { try view(context, 3) }
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) { try await context.publish(volume) }
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) { try await renderVolume(session, volume) }
  }

  @Test("context close rejects new admission and waits for an existing source borrower")
  func closeDuringBorrow() async throws {
    let context = try await context()
    let session = try view(context, 1)
    let volume = try volume()
    let handle = try await context.publish(volume)
    let token = try await context.residency.acquire(handle, expectedVolumeIdentity: volume.contentIdentity,
      expectedDeviceRegistryID: context.deviceRegistryID, expectedLedgerIdentity: context.ledger.ledgerIdentity)
    let closing = Task { try await context.closeAndDrain() }
    for _ in 0..<100 where await context.snapshot().state == .open { await Task.yield() }
    #expect(await context.snapshot().state == .closing)
    #expect(throws: MetalContractError.residentVolumeSessionClosed) { try session.selectResidentVolume(handle) }
    #expect(await context.snapshot().residency.activeUseCount == 1)
    try await context.residency.release(token)
    let closed = try await closing.value
    #expect(closed.state == .closed && closed.resources.residentBytes == 0)
    try await drained(context)
  }

  private func context(seed: UInt8 = 1, limit: Int = 8) async throws -> MetalRenderContext {
    try await .init(residencyIdentity: .init(opaqueIdentity: opaque("residency", seed)),
      ledgerIdentity: .init(opaqueIdentity: opaque("ledger", seed)),
      resourceBudget: .init(maximumResidentBytes: 4 * 1024 * 1024, allocationGranularityBytes: 16 * 1024),
      maximumSessionCount: limit)
  }

  private func view(_ context: MetalRenderContext, _ seed: UInt8) throws -> MetalRenderSession {
    let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(),
      surfaceIdentity: .init(opaqueIdentity: opaque("surface", seed)), viewport: .init(columns: 4, rows: 4))
    return try context.makeSession(target: target, sessionIdentity: .init(opaqueIdentity: opaque("session", seed)),
      presentationAuthorityIdentity: .init(opaqueIdentity: opaque("authority", seed)),
      policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
        maximumPixelCount: 16, maximumSamplesPerRay: 4, maximumTotalSamples: 64,
        presentationReconstructionRadius: 0, presentationHistoryWeight: 0,
        presentationRayRaster: nil, presentationHistoryMotionScale: nil,
        retainsPresentationHistory: true)],
        interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
        promotionEvidenceCount: 2, initialRungIndex: 0), observationCapacity: 8)
  }

  private func volume() throws -> NativeScalarVolume {
    try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 32, 64, 96, 128, 160, 192, 255])
  }

  private func renderVolume(_ session: MetalRenderSession, _ volume: NativeScalarVolume) async throws {
    let scene = try RenderScene(volume: volume,
      camera: .init(nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
        columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
        viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2),
      transferFunction: .init(controlPoints: [
        .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
        .init(scalar: 255, value: .init(red: 1, green: 0.5, blue: 0.25, opacity: 0.9))]),
      background: .init(red: 0, green: 0, blue: 0, opacity: 1))
    guard case .presented(let frame) = try await session.submit(scene: scene, mode: .settled,
      presentationEvidence: .scheduled) else { Issue.record("volume suppressed"); return }
    #expect(frame.presentation.presented.evidence == .scheduled)
    #expect(frame.presentation.transientPhysicalAllocationCount == 4)
    #expect(frame.presentation.transientPhysicalReleaseCount == 4)
  }

  private func plane(_ field: ScalarImageField) throws -> ScalarPlaneRenderRequest {
    try .init(sampling: .init(field: field, grid: .init(
      frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
        yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
      columns: 4, rows: 4, columnSpacing: 0.5, rowSpacing: 0.5),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: .nearest, values: .stored, reduction: .mean),
      displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
      mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 1),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
  }

  private func drained(_ context: MetalRenderContext) async throws {
    let result = try await context.closeAndDrain()
    #expect(result.state == .closed)
    #expect(result.registeredSessionCount == 0)
    #expect(result.inFlightSourceOperationCount == 0)
    #expect(result.presentationObservers.activeCount == 0)
    #expect(result.resources.activeReservationCount == 0 && result.resources.residentBytes == 0)
    #expect(result.resources.cumulativeReservedBytes == result.resources.cumulativeReleasedBytes)
    #expect(result.residency.livePhysicalAllocationCount == 0)
    #expect(result.residency.lifetimePhysicalAllocationCount == result.residency.lifetimePhysicalReleaseCount)
  }

  private func opaque(_ name: String, _ seed: UInt8) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.shared-context.\(name).v1"), canonicalPayload: [seed])
  }
}
