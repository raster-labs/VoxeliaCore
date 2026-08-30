// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PA04 resident-volume preflight", .serialized)
struct PA04MetalResidentPreflightTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func volume(
    dimensions: (Int, Int, Int) = (8, 8, 8),
    seed: UInt8 = 1
  ) throws -> NativeScalarVolume {
    let count = dimensions.0 * dimensions.1 * dimensions.2
    let values = (0..<count).map { index in
      UInt8(truncatingIfNeeded: index &+ Int(seed))
    }
    return try PH03Fixture.volume(dimensions: dimensions, values: values)
  }

  private func policy() throws -> RenderPolicyConfiguration {
    try RenderPolicyConfiguration(
      qualityRungs: [
        RenderQualityCommitment(
          sampleStepLength: 1,
          referenceSampleLength: 1,
          maximumPixelCount: 4_096,
          maximumSamplesPerRay: 16,
          maximumTotalSamples: 65_536
        ),
      ],
      interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      promotionEvidenceCount: 2,
      initialRungIndex: 0
    )
  }

  private func scene(volume: NativeScalarVolume) throws -> RenderScene {
    try RenderScene(
      volume: volume,
      camera: ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1,
        rowSpacing: 1,
        depth: 8
      ),
      transferFunction: RenderTransferFunction(controlPoints: [
        RenderTransferControlPoint(
          scalar: 0,
          value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        ),
        RenderTransferControlPoint(
          scalar: 255,
          value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
        ),
      ]),
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
  }

  private func deviceOverflowVolume() throws -> NativeScalarVolume {
    let source = try volume(dimensions: (2, 2, 2), seed: 1)
    return try NativeScalarVolume(
      storage: source.storage,
      layout: source.layout,
      byteOrder: source.byteOrder,
      significantBits: source.significantBits,
      calibration: LinearCalibration(
        slope: Double(Float.greatestFiniteMagnitude) * 2,
        intercept: 0
      ),
      polarity: source.polarity,
      geometry: source.geometry,
      sourceIdentity: opaque("voxelia.tests.pa04.preflight-overflow-volume.v1", 1)
    )
  }

  @MainActor
  private func session(
    byte: UInt8,
    maximumResidentBytes: UInt64
  ) async throws -> MetalRenderSession {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: RenderPresentationSurfaceIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.preflight-surface.v1", byte)
      ),
      viewport: RenderViewport(columns: 8, rows: 8),
      device: device
    )
    target.setActive(false)
    return try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.preflight-session.v1", byte)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.preflight-residency.v1", byte)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.preflight-ledger.v1", byte)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: maximumResidentBytes,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.preflight-authority.v1", byte)
      ),
      policyConfiguration: policy(),
      observationCapacity: 8
    )
  }

  @MainActor
  @Test("preflight exactly predicts publication without allocating or reserving")
  func exactFootprintWithoutAllocation() async throws {
    let renderSession = try await session(
      byte: 1,
      maximumResidentBytes: 16 * 1_024 * 1_024
    )
    let source = try volume()
    let before = await renderSession.snapshot()
    let footprint = try await renderSession.preflightResidentVolume(source)
    let preflighted = await renderSession.snapshot()

    #expect(footprint.requestedBytes > 0)
    #expect(footprint.accountedBytes >= footprint.requestedBytes)
    #expect(preflighted.resources == before.resources)
    #expect(preflighted.residency == before.residency)
    #expect(preflighted.residency.state == .empty)
    #expect(preflighted.residency.livePhysicalAllocationCount == 0)
    #expect(preflighted.residency.lifetimePhysicalAllocationCount == 0)
    #expect(preflighted.residency.lifetimePublicationCount == 0)
    #expect(preflighted.inFlightOperationCount == 0)
    #expect(preflighted.submittedFrameTotal == 0)
    #expect(preflighted.failedSubmittedFrameTotal == 0)
    #expect(preflighted.resources.activeReservationCount == 0)
    #expect(preflighted.resources.residentBytes == 0)
    #expect(preflighted.resources.highWaterBytes == 0)
    #expect(preflighted.resources.lifetimeReservationCount == 0)
    #expect(
      preflighted.resources.cumulativeReservedBytes
        == before.resources.cumulativeReservedBytes
    )

    _ = try await renderSession.publish(source)
    let published = await renderSession.snapshot()
    #expect(published.residency.requestedResidentBytes == footprint.requestedBytes)
    #expect(published.residency.accountedResidentBytes == footprint.accountedBytes)
    #expect(published.resources.residentBytes == footprint.accountedBytes)
    #expect(published.residency.livePhysicalAllocationCount == 1)
    #expect(published.resources.activeReservationCount == 1)

    await #expect(throws: MetalContractError.residentVolumeDuplicate) {
      try await renderSession.preflightResidentVolume(source)
    }
    let closed = try await renderSession.closeAndDrain()
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.resources.residentBytes == 0)
  }

  @MainActor
  @Test("combined workload preflight admits the independently rounded peak")
  func combinedPeakAdmission() async throws {
    let source = try volume()
    let wide = try await session(byte: 3, maximumResidentBytes: 16 * 1_024 * 1_024)
    let before = await wide.snapshot()
    let workload = try await wide.preflightInitialResidentPresentation(
      scene: scene(volume: source),
      mode: .settled
    )
    let after = await wide.snapshot()

    #expect(workload.residentVolume.accountedBytes > 0)
    #expect(workload.transientFrame.accountedBytes > 0)
    #expect(workload.requestIdentity.bytes.count == 32)
    #expect(
      workload.combinedPeakRequestedBytes
        == workload.residentVolume.requestedBytes + workload.transientFrame.requestedBytes
    )
    #expect(
      workload.combinedPeakAccountedBytes
        == workload.residentVolume.accountedBytes + workload.transientFrame.accountedBytes
    )
    #expect(after.resources == before.resources)
    #expect(after.residency == before.residency)
    #expect(after.submittedFrameTotal == 0)
    #expect(after.failedSubmittedFrameTotal == 0)
    _ = try await wide.closeAndDrain()

    let exact = try await session(
      byte: 4,
      maximumResidentBytes: workload.combinedPeakAccountedBytes
    )
    #expect(
      try await exact.preflightInitialResidentPresentation(
        scene: scene(volume: source),
        mode: .settled
      ) == workload
    )
    _ = try await exact.publish(source)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await exact.submit(scene: scene(volume: source), mode: .settled)
    }
    let exactAfterFrame = await exact.snapshot()
    #expect(exactAfterFrame.resources.highWaterBytes == workload.combinedPeakAccountedBytes)
    #expect(exactAfterFrame.resources.residentBytes == workload.residentVolume.accountedBytes)
    _ = try await exact.closeAndDrain()

    let constrained = try await session(
      byte: 5,
      maximumResidentBytes: workload.combinedPeakAccountedBytes - 1
    )
    let volumeOnly = try await constrained.preflightResidentVolume(source)
    #expect(volumeOnly == workload.residentVolume)
    let constrainedBefore = await constrained.snapshot()
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await constrained.preflightInitialResidentPresentation(
        scene: scene(volume: source),
        mode: .settled
      )
    }
    let constrainedAfter = await constrained.snapshot()
    #expect(constrainedAfter.resources == constrainedBefore.resources)
    #expect(constrainedAfter.residency == constrainedBefore.residency)
    _ = try await constrained.publish(source)
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await constrained.submit(scene: scene(volume: source), mode: .settled)
    }
    let constrainedAfterFrame = await constrained.snapshot()
    #expect(
      constrainedAfterFrame.resources.highWaterBytes
        == workload.residentVolume.accountedBytes
    )
    #expect(
      constrainedAfterFrame.resources.residentBytes
        == workload.residentVolume.accountedBytes
    )
    _ = try await constrained.closeAndDrain()
  }

  @MainActor
  @Test("non-finite device scalar conversion refuses every admission path")
  func deviceScalarConversionRefusal() async throws {
    let source = try deviceOverflowVolume()
    let renderSession = try await session(
      byte: 6,
      maximumResidentBytes: 16 * 1_024 * 1_024
    )
    let before = await renderSession.snapshot()
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await renderSession.preflightResidentVolume(source)
    }
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await renderSession.preflightInitialResidentPresentation(
        scene: scene(volume: source),
        mode: .settled
      )
    }
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await renderSession.publish(source)
    }
    let after = await renderSession.snapshot()
    #expect(after.resources == before.resources)
    #expect(after.residency == before.residency)
    #expect(after.submittedFrameTotal == 0)
    #expect(after.failedSubmittedFrameTotal == 0)

    let ledger = BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: try opaque("voxelia.tests.pa04.preflight-executor-ledger.v1", 1)
      ),
      budget: try ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      )
    )
    let request = try RenderRequest(
      scene: scene(volume: source),
      viewport: RenderViewport(columns: 8, rows: 8),
      quality: policy().qualityRungs[0],
      outputProfile: .linearPremultipliedRGBA64,
      outputIntent: .offscreenReadback
    )
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await MetalVolumeExecutor().execute(
        request: request,
        ledger: ledger,
        reservationIdentity: ResourceReservationIdentity(
          opaqueIdentity: opaque("voxelia.tests.pa04.preflight-executor-reservation.v1", 1)
        )
      )
    }
    #expect((await ledger.snapshot()).activeReservationCount == 0)
    #expect((await ledger.snapshot()).lifetimeReservationCount == 0)
    #expect(
      MetalRefusalRegistry.identity(for: .deviceScalarConversionNotFinite).code
        == "VOX-MTL-037"
    )
    _ = try await renderSession.closeAndDrain()
  }

  @MainActor
  @Test("invalid and over-budget preflights refuse with zero resource effects")
  func refusalHasZeroResourceEffects() async throws {
    let renderSession = try await session(byte: 2, maximumResidentBytes: 1)
    await #expect(throws: MetalContractError.unsupportedVolumeDimensions) {
      try await renderSession.preflightResidentVolume(
        volume(dimensions: (1, 2, 2))
      )
    }
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await renderSession.preflightResidentVolume(volume())
    }
    let cancellable = try volume(dimensions: (64, 64, 64))
    let cancelledPreflight = Task { @MainActor in
      try await renderSession.preflightResidentVolume(cancellable)
    }
    cancelledPreflight.cancel()
    await #expect(throws: CancellationError.self) {
      try await cancelledPreflight.value
    }

    let refused = await renderSession.snapshot()
    #expect(refused.residency.state == .empty)
    #expect(refused.residency.residentVolumeCount == 0)
    #expect(refused.residency.livePhysicalAllocationCount == 0)
    #expect(refused.residency.highWaterPhysicalAllocationCount == 0)
    #expect(refused.residency.lifetimePhysicalAllocationCount == 0)
    #expect(refused.residency.lifetimePublicationCount == 0)
    #expect(refused.inFlightOperationCount == 0)
    #expect(refused.submittedFrameTotal == 0)
    #expect(refused.failedSubmittedFrameTotal == 0)
    #expect(refused.resources.activeReservationCount == 0)
    #expect(refused.resources.residentBytes == 0)
    #expect(refused.resources.highWaterBytes == 0)
    #expect(refused.resources.cumulativeReservedBytes == 0)
    #expect(refused.resources.cumulativeReleasedBytes == 0)
    #expect(refused.resources.lifetimeReservationCount == 0)

    let closed = try await renderSession.closeAndDrain()
    #expect(closed.resources.residentBytes == 0)
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await renderSession.preflightResidentVolume(volume())
    }
  }
}
