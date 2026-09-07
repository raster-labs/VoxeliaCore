// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import Testing
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@testable import VoxeliaMetal

@Suite("D87 optimized Release resident-frame lifetime", .serialized)
struct D87MetalResidentReleaseLifetimeTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func volume() throws -> NativeScalarVolume {
    let values = (0..<(8 * 8 * 8)).map { UInt8(truncatingIfNeeded: $0) }
    return try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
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
          value: RenderLinearRGBA(red: 0.8, green: 0.4, blue: 0.2, opacity: 0.9)
        ),
      ]),
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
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
        )
      ],
      interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      promotionEvidenceCount: 2,
      initialRungIndex: 0
    )
  }

  @MainActor
  private func inactiveSession() async throws -> MetalRenderSession {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    let surface = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.d87.release-surface.v1", 1)
    )
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: surface,
      viewport: RenderViewport(columns: 8, rows: 8),
      device: device
    )
    target.setActive(false)
    return try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.d87.release-session.v1", 1)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.d87.release-residency.v1", 1)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.d87.release-ledger.v1", 1)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.d87.release-authority.v1", 1)
      ),
      policyConfiguration: policy(),
      observationCapacity: 8
    )
  }

  @MainActor
  @Test("inactive error survives child-task unwind and transient ownership releases")
  func inactiveErrorEscapesChildTask() async throws {
    let session = try await inactiveSession()
    let source = try volume()
    _ = try await session.publish(source)
    let before = await session.snapshot()
    let submission = Task { @MainActor in
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }

    do {
      _ = try await submission.value
      Issue.record("inactive target unexpectedly accepted a resident presentation")
    } catch let error as MetalContractError {
      #expect(error == .presentationTargetInactive)
    } catch {
      Issue.record("inactive error changed type while escaping child task: \(error)")
    }

    let failed = await session.snapshot()
    #expect(failed.submittedFrameTotal == before.submittedFrameTotal + 1)
    #expect(failed.failedSubmittedFrameTotal == before.failedSubmittedFrameTotal + 1)
    // The resident reservation and the session's block ranges (prepared for
    // the march before the target refused, session-owned like the history)
    // stay; the frame's own transient reservation is the one released.
    #expect(failed.resources.activeReservationCount == 2)
    #expect(session.residentBlockRanges.isAllocated)
    #expect(
      failed.resources.lifetimeReservationCount == before.resources.lifetimeReservationCount + 2)
    let (expectedReservedBytes, accountingOverflow) =
      failed.resources.cumulativeReleasedBytes.addingReportingOverflow(
        failed.resources.residentBytes
      )
    #expect(!accountingOverflow)
    #expect(
      failed.resources.cumulativeReservedBytes == expectedReservedBytes
    )
    #expect(failed.residency.activeUseCount == 0)
    #expect(
      failed.residency.livePhysicalAllocationCount
        == before.residency.livePhysicalAllocationCount
    )
    #expect(
      failed.residency.highWaterPhysicalAllocationCount
        == before.residency.highWaterPhysicalAllocationCount
    )
    #expect(
      failed.residency.lifetimePhysicalAllocationCount
        == before.residency.lifetimePhysicalAllocationCount
    )
    #expect(
      failed.residency.lifetimePhysicalReleaseCount
        == before.residency.lifetimePhysicalReleaseCount
    )
    #expect(!failed.residency.physicalAllocationAccountingViolation)

    let closed = try await session.closeAndDrain()
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes)
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(!closed.residency.physicalAllocationAccountingViolation)
  }
}
