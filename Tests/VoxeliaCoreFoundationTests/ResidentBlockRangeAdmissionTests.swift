// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

/// Independently generated fields witness optional-cache admission without
/// relying on a visible window or treating an inactive target as a GPU pass.
@Suite("Resident block-range admission recovery", .serialized)
struct ResidentBlockRangeAdmissionTests {
  @MainActor
  @Test("a preview cache cannot consume the admitted full-frame capacity")
  func previewThenFullFrame() async throws {
    try await verifyPreviewThenFullFrame(shortfall: 0)
  }

  @MainActor
  @Test("reclaiming the cache does not hide a genuine full-frame budget refusal")
  func genuineFrameBudgetRefusal() async throws {
    try await verifyPreviewThenFullFrame(shortfall: 16_384)
  }

  @MainActor
  private func verifyPreviewThenFullFrame(shortfall: UInt64) async throws {
    let volume = try Self.volume(edge: 32, value: 150)
    let scene = try Self.scene(volume)
    let wide = try await Self.session(byte: 1, viewportEdge: 128)
    let workload = try await wide.preflightInitialResidentPresentation(scene: scene, mode: .settled)
    _ = try await wide.closeAndDrain()
    let session = try await Self.session(
      byte: 2, viewportEdge: 128,
      budget: workload.combinedPeakAccountedBytes - shortfall
    )
    _ = try await session.publish(volume)
    let interaction = try RenderPolicyInteractionIdentity(opaqueIdentity: Self.opaque("interaction", 2))
    _ = try session.beginInteraction(interaction)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      _ = try await session.submit(scene: scene, mode: .interactive)
    }
    #expect(session.residentBlockRanges.isAllocated)
    let cached = await session.snapshot()
    #expect(cached.resources.residentBytes > workload.residentVolume.accountedBytes)
    _ = try session.concludeInteraction(interaction)
    let expected: MetalContractError = shortfall == 0
      ? .presentationTargetInactive : .residentVolumeBudgetExceeded
    await #expect(throws: expected) {
      _ = try await session.submit(scene: scene, mode: .settled)
    }
    #expect(!session.residentBlockRanges.isAllocated)
    let after = await session.snapshot()
    #expect(after.resources.residentBytes == workload.residentVolume.accountedBytes)
    #expect(after.resources.activeReservationCount == 1)
    #expect(after.resources.highWaterBytes <= workload.combinedPeakAccountedBytes - shortfall)
    try await Self.verifyDrain(session)
  }

  @MainActor
  @Test("old ranges cannot prevent an otherwise-admitted replacement volume")
  func replacementReclaimsOldRanges() async throws {
    let first = try Self.volume(edge: 32, value: 150)
    let replacement = try Self.volume(edge: 40, value: 180)
    let wide = try await Self.session(byte: 3, viewportEdge: 16)
    let footprint = try await wide.preflightResidentVolume(replacement)
    _ = try await wide.closeAndDrain()
    let session = try await Self.session(
      byte: 4, viewportEdge: 16, budget: footprint.accountedBytes
    )
    _ = try await session.publish(first)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      _ = try await session.submit(scene: Self.scene(first), mode: .settled)
    }
    #expect(session.residentBlockRanges.isAllocated)
    let replaced = try await session.publish(replacement, replacementPolicy: .replaceExisting)
    #expect(replaced.volumeIdentity == replacement.contentIdentity)
    #expect(!session.residentBlockRanges.isAllocated)
    let after = await session.snapshot()
    #expect(after.residency.lifetimePublicationCount == 2)
    #expect(after.residency.lifetimePhysicalReleaseCount == 1)
    #expect(after.resources.residentBytes == footprint.accountedBytes)
    try await Self.verifyDrain(session)
  }

  @MainActor
  @Test("budget recovery never releases a cache held by another operation")
  func concurrentCacheUseCannotBeReclaimed() async throws {
    let session = try await Self.session(byte: 5, viewportEdge: 16)
    let volume = try Self.volume(edge: 32, value: 150)
    _ = try await session.publish(volume)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      _ = try await session.submit(scene: Self.scene(volume), mode: .settled)
    }
    let ranges = session.residentBlockRanges
    #expect(ranges.isAllocated)
    // A foreign ledger is safe here only because no release may be attempted.
    let ledger = BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity: Self.opaque("foreign-ledger", 5)),
      budget: try ResourceBudget(maximumResidentBytes: 16_777_216, allocationGranularityBytes: 16_384)
    )
    try ranges.beginUse()
    try ranges.beginUse()
    #expect(ranges.canPrepareForCurrentUse(volumeIdentity: volume.contentIdentity))
    #expect(try await ranges.releaseIfSoleUser(ledger: ledger) == false)
    #expect(ranges.isAllocated)
    ranges.endUse()
    ranges.endUse()
    try await Self.verifyDrain(session)
  }

  @Test("overlapping first users omit optional ranges instead of racing a reservation")
  func concurrentFirstPreparationIsOptional() throws {
    let volume = try Self.volume(edge: 8, value: 150)
    let ranges = MetalResidentBlockRanges(
      reservationIdentity: try ResourceReservationIdentity(opaqueIdentity: Self.opaque("ranges", 6))
    )
    try ranges.beginUse()
    #expect(ranges.canPrepareForCurrentUse(volumeIdentity: volume.contentIdentity))
    try ranges.beginUse()
    #expect(!ranges.canPrepareForCurrentUse(volumeIdentity: volume.contentIdentity))
    ranges.endUse()
    ranges.endUse()
  }

  @MainActor
  private static func verifyDrain(_ session: MetalRenderSession) async throws {
    let closed = try await session.closeAndDrain()
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes)
  }

  private static func opaque(_ suffix: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    try VoxeliaOpaqueIdentity(
      domain: VoxeliaDigestDomain("voxelia.tests.range-admission.\(suffix).v1"),
      canonicalPayload: [byte]
    )
  }

  private static func volume(edge: Int, value: UInt8) throws -> NativeScalarVolume {
    try PH03Fixture.volume(
      dimensions: (edge, edge, edge), values: [UInt8](repeating: value, count: edge * edge * edge)
    )
  }

  private static func scene(_ volume: NativeScalarVolume) throws -> RenderScene {
    try RenderScene(
      volume: volume,
      camera: ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1, rowSpacing: 1, depth: 9
      ),
      transferFunction: RenderTransferFunction(controlPoints: [
        RenderTransferControlPoint(scalar: 0, value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)),
        RenderTransferControlPoint(scalar: 40, value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)),
        RenderTransferControlPoint(scalar: 255, value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 0.5)),
      ]),
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
  }

  @MainActor
  private static func session(
    byte: UInt8, viewportEdge: Int, budget: UInt64 = 16_777_216
  ) async throws -> MetalRenderSession {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalContractError.deviceUnavailable }
    let viewport = try RenderViewport(columns: viewportEdge, rows: viewportEdge)
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface", byte)),
      viewport: viewport, device: device
    )
    target.setActive(false)
    func quality(rayRaster: RenderViewport? = nil) throws -> RenderQualityCommitment {
      try RenderQualityCommitment(
        sampleStepLength: 0.5, referenceSampleLength: 1,
        maximumPixelCount: UInt64(viewport.pixelCount), maximumSamplesPerRay: 64,
        maximumTotalSamples: UInt64(viewport.pixelCount) * 64,
        presentationReconstructionRadius: 0,
        presentationHistoryWeight: 0,
        presentationRayRaster: rayRaster,
        presentationHistoryMotionScale: nil,
        retainsPresentationHistory: false
      )
    }
    return try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(opaqueIdentity: opaque("session", byte)),
      residencyIdentity: MetalVolumeResidencyIdentity(opaqueIdentity: opaque("residency", byte)),
      ledgerIdentity: ResourceLedgerIdentity(opaqueIdentity: opaque("ledger", byte)),
      resourceBudget: ResourceBudget(maximumResidentBytes: budget, allocationGranularityBytes: 16_384),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(opaqueIdentity: opaque("authority", byte)),
      policyConfiguration: RenderPolicyConfiguration(
        qualityRungs: [quality(rayRaster: RenderViewport(columns: 16, rows: 16))],
        settledQuality: quality(),
        interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
        settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
        promotionEvidenceCount: 2, initialRungIndex: 0
      ),
      observationCapacity: 16
    )
  }
}
