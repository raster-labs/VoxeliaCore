// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaInteraction
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PA04 interaction and resident render-session composition", .serialized)
struct PA04CombinedInteractionRenderSessionTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func volume() throws -> NativeScalarVolume {
    let values = (0..<(8 * 8 * 8)).map { index in
      UInt8(truncatingIfNeeded: index &+ 7)
    }
    return try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
  }

  private func interactionState(
    cameraOffset: Double,
    columns: Int,
    rows: Int,
    colorOffset: Double
  ) throws -> InteractionRenderState {
    try InteractionRenderState(
      camera: ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: cameraOffset, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1,
        rowSpacing: 1,
        depth: 8
      ),
      viewport: RenderViewport(columns: columns, rows: rows),
      transferFunction: RenderTransferFunction(controlPoints: [
        RenderTransferControlPoint(
          scalar: 0,
          value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        ),
        RenderTransferControlPoint(
          scalar: 255,
          value: RenderLinearRGBA(
            red: 0.8,
            green: 0.4 + colorOffset,
            blue: 0.2,
            opacity: 0.9
          )
        ),
      ])
    )
  }

  private func scene(
    volume: NativeScalarVolume,
    state: InteractionRenderState
  ) throws -> RenderScene {
    try RenderScene(
      volume: volume,
      camera: state.camera,
      transferFunction: state.transferFunction,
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
        ),
      ],
      interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      promotionEvidenceCount: 2,
      initialRungIndex: 0
    )
  }

  @MainActor
  @Test("transaction state and policy identity drive interactive to settled residency")
  func interactionTransactionRenderSessionIntegration() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let initialState = try interactionState(
      cameraOffset: 0,
      columns: 8,
      rows: 8,
      colorOffset: 0
    )
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: RenderPresentationSurfaceIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-surface.v1", 1)
      ),
      viewport: initialState.viewport,
      device: device
    )
    target.setActive(false)
    let session = try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-render-session.v1", 1)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-residency.v1", 1)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-ledger.v1", 1)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-authority.v1", 1)
      ),
      policyConfiguration: policy(),
      observationCapacity: 8
    )
    let source = try volume()
    _ = try await session.publish(source)

    let transaction = InteractionTransactionSession(
      sessionIdentity: try InteractionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.combined-transaction.v1", 1)
      )
    )
    let gestureIdentity = try InteractionGestureIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.combined-gesture.v1", 1)
    )
    let initial = try await transaction.begin(
      gestureIdentity: gestureIdentity,
      state: initialState
    )
    #expect(try await transaction.intentDecision(for: initial) == .current)
    let commitment = try session.beginInteraction(
      initial.renderPolicyInteractionIdentity
    )
    #expect(
      commitment.interactionIdentity == initial.renderPolicyInteractionIdentity
    )
    try session.resize(to: initial.state.viewport)
    #expect(target.descriptor.viewport == initial.state.viewport)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(
        scene: scene(volume: source, state: initial.state),
        mode: .interactive
      )
    }

    let updatedState = try interactionState(
      cameraOffset: 0.25,
      columns: 10,
      rows: 6,
      colorOffset: 0.1
    )
    let updated = try await transaction.update(from: initial, state: updatedState)
    #expect(
      updated.renderPolicyInteractionIdentity
        == initial.renderPolicyInteractionIdentity
    )
    #expect(
      try await transaction.intentDecision(for: initial)
        == .suppressed(.superseded)
    )
    #expect(try await transaction.intentDecision(for: updated) == .current)
    try session.resize(to: updated.state.viewport)
    #expect(target.descriptor.viewport == updated.state.viewport)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(
        scene: scene(volume: source, state: updated.state),
        mode: .interactive
      )
    }

    let handoff = try await transaction.end(updated)
    #expect(handoff.state == updatedState)
    #expect(
      try await transaction.settledHandoffDecision(for: handoff) == .admitted
    )
    let conclusion = try session.concludeInteraction(
      handoff.intent.renderPolicyInteractionIdentity
    )
    #expect(
      conclusion.endedCommitment.interactionIdentity
        == handoff.intent.renderPolicyInteractionIdentity
    )
    try session.resize(to: handoff.state.viewport)
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(
        scene: scene(volume: source, state: handoff.state),
        mode: .settled
      )
    }

    let evidence = await session.snapshot()
    #expect(evidence.target.viewport == handoff.state.viewport)
    #expect(evidence.policy.activeCommitment == nil)
    #expect(evidence.submittedFrameTotal == 3)
    #expect(evidence.failedSubmittedFrameTotal == 3)
    #expect(evidence.presentedFrameTotal == 0)
    #expect(evidence.residency.lifetimePublicationCount == 1)
    #expect(evidence.residency.lifetimeReuseCount == 3)
    // The resident reservation plus the session's block ranges, prepared for
    // the first march the inactive target then refused; both drain at close.
    #expect(evidence.resources.activeReservationCount == 2)
    #expect(session.residentBlockRanges.isAllocated)

    _ = try await transaction.close()
    let closed = try await session.closeAndDrain()
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(
      closed.resources.cumulativeReservedBytes
        == closed.resources.cumulativeReleasedBytes
    )
  }
}
