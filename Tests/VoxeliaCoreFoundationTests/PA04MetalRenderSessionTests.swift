// SPDX-License-Identifier: MIT

import Testing
#if os(macOS)
import AppKit
#endif
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PA04 Core-owned Metal render session", .serialized)
struct PA04MetalRenderSessionTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func volume(_ seed: UInt8) throws -> NativeScalarVolume {
    var values = [UInt8]()
    values.reserveCapacity(8 * 8 * 8)
    for index in 0..<(8 * 8 * 8) {
      values.append(UInt8(truncatingIfNeeded: index &+ Int(seed)))
    }
    return try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
  }

  private func scene(
    volume: NativeScalarVolume,
    cameraOffset: Double = 0,
    colorOffset: Double = 0
  ) throws -> RenderScene {
    try RenderScene(
      volume: volume,
      camera: ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: cameraOffset, y: 0, z: -0.5),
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
          value: RenderLinearRGBA(
            red: 0.8,
            green: 0.4 + colorOffset,
            blue: 0.2,
            opacity: 0.9
          )
        ),
      ]),
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
  }

  private func policy(
    interactivePresentationEvidence: RenderPresentationEvidence = .onGlass,
    retainsPresentationHistory: Bool = false
  ) throws -> RenderPolicyConfiguration {
    try RenderPolicyConfiguration(
      qualityRungs: [
        RenderQualityCommitment(
          sampleStepLength: 1,
          referenceSampleLength: 1,
          maximumPixelCount: 4_096,
          maximumSamplesPerRay: 16,
          maximumTotalSamples: 65_536,
          presentationReconstructionRadius: 0,
          presentationHistoryWeight: 0,
          presentationRayRaster: nil,
          presentationHistoryMotionScale: nil,
          retainsPresentationHistory: retainsPresentationHistory
        ),
      ],
      interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      promotionEvidenceCount: 2,
      initialRungIndex: 0,
      interactivePresentationEvidence: interactivePresentationEvidence
    )
  }

  @Test("the on-glass observer delivers once from the handler value or the presented-time property")
  func onGlassObserverDelivery() async throws {
    // Handler value already recorded: delivered immediately, exactly once.
    let handlerProbe = OnGlassProbe()
    MetalVolumeExecutor.observeOnGlass(
      readCallback: { 1.25 },
      readProperty: { 0 },
      onGlass: { handlerProbe.record($0) },
      attempts: 3,
      interval: .milliseconds(1)
    )
    let fromHandler = await handlerProbe.wait()
    #expect(fromHandler.map(\.nanoseconds) == [1_250_000_000])
    // No handler; the property becomes observable on a later attempt.
    let propertyProbe = OnGlassProbe()
    let calls = MetalCallbackCounter()
    MetalVolumeExecutor.observeOnGlass(
      readCallback: { nil },
      readProperty: { calls.increment() >= 3 ? 2.5 : 0 },
      onGlass: { propertyProbe.record($0) },
      attempts: 10,
      interval: .milliseconds(1)
    )
    let fromProperty = await propertyProbe.wait()
    #expect(fromProperty.map(\.nanoseconds) == [2_500_000_000])
    // Neither ever appears: nothing is delivered.
    let silentProbe = OnGlassProbe()
    MetalVolumeExecutor.observeOnGlass(
      readCallback: { nil },
      readProperty: { 0 },
      onGlass: { silentProbe.record($0) },
      attempts: 3,
      interval: .milliseconds(1)
    )
    try await Task.sleep(for: .milliseconds(60))
    #expect(silentProbe.recorded().isEmpty)
  }

  @Test("scheduled interactive evidence is identity-bearing and settled evidence stays on-glass")
  func scheduledEvidenceConfiguration() throws {
    let historical = try policy()
    let scheduled = try policy(interactivePresentationEvidence: .scheduled)
    #expect(historical.interactivePresentationEvidence == .onGlass)
    #expect(scheduled.interactivePresentationEvidence == .scheduled)
    #expect(historical.contentIdentity != scheduled.contentIdentity)
    let again = try policy(interactivePresentationEvidence: .scheduled)
    #expect(again.contentIdentity == scheduled.contentIdentity)
    #expect(RenderPresentationEvidence.onGlass.rawValue == "onGlass")
    #expect(RenderPresentationEvidence.scheduled.rawValue == "scheduled")
  }

  @Test("a retaining interactive commitment keeps the presentation history across the interaction boundary")
  @MainActor
  func retainedHistoryAcrossInteractions() async throws {
    let viewport = try RenderViewport(columns: 8, rows: 8)
    for retains in [false, true] {
      let (session, _) = try await makeSession(
        byte: retains ? 41 : 40,
        viewport: viewport,
        targetActive: false,
        policyConfiguration: policy(retainsPresentationHistory: retains)
      )
      let scene = try scene(volume: volume(retains ? 7 : 6), colorOffset: 0)
      session.presentationHistory.markPresented(
        camera: scene.camera,
        contentIdentity: scene.presentationContentIdentity
      )
      #expect(session.presentationHistory.holdsPresentedRaster)
      let identity = try RenderPolicyInteractionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.retained-history.v1", retains ? 1 : 0)
      )
      _ = try session.beginInteraction(identity)
      #expect(session.presentationHistory.holdsPresentedRaster == retains)
      _ = try session.concludeInteraction(identity)
      if retains {
        // A resize still starts afresh.
        try session.resize(to: RenderViewport(columns: 16, rows: 8))
        #expect(!session.presentationHistory.holdsPresentedRaster)
      }
      _ = try await session.closeAndDrain()
    }
  }

  @MainActor
  private func makeSession(
    byte: UInt8,
    viewport: RenderViewport,
    targetActive: Bool,
    maximumResidentBytes: UInt64 = 16 * 1_024 * 1_024,
    policyConfiguration: RenderPolicyConfiguration? = nil
  ) async throws -> (MetalRenderSession, MetalLayerPresentationTarget) {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    let surface = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.session-surface.v1", byte)
    )
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: surface,
      viewport: viewport,
      device: device
    )
    target.setActive(targetActive)
    let session = try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.render-session.v1", byte)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.session-residency.v1", byte)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.session-ledger.v1", byte)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: maximumResidentBytes,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.session-authority.v1", byte)
      ),
      policyConfiguration: policyConfiguration ?? policy(),
      observationCapacity: 16
    )
    return (session, target)
  }

  @MainActor
  @Test("session binds policy target residency and drains every resource on close")
  func lifecycleAndDrain() async throws {
    let (session, _) = try await makeSession(
      byte: 1,
      viewport: RenderViewport(columns: 8, rows: 8),
      targetActive: false
    )
    let source = try volume(1)
    _ = try await session.publish(source)
    let resident = await session.snapshot()
    #expect(resident.state == .open)
    #expect(resident.residency.lifetimePublicationCount == 1)
    #expect(resident.residency.residentVolumeCount == 1)
    #expect(resident.resources.activeReservationCount == 1)

    await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
      try await session.submit(
        scene: scene(volume: volume(2)),
        mode: .settled
      )
    }
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }
    let failed = await session.snapshot()
    #expect(failed.submittedFrameTotal == 2)
    #expect(failed.failedSubmittedFrameTotal == 2)
    #expect(failed.presentedFrameTotal == 0)
    #expect(failed.presentation.recordedTotal == 0)
    #expect(failed.residency.lifetimePublicationCount == 1)
    #expect(failed.residency.lifetimeReuseCount == 1)
    // The resident reservation plus the session's block ranges, prepared for
    // the march the inactive target then refused; both drain at close.
    #expect(failed.resources.activeReservationCount == 2)
    #expect(session.residentBlockRanges.isAllocated)

    let closed = try await session.closeAndDrain()
    #expect(closed.state == .closed)
    #expect(closed.inFlightOperationCount == 0)
    #expect(closed.execution.isClosed)
    #expect(closed.residency.state == .closed)
    #expect(closed.residency.residentVolumeCount == 0)
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(
      closed.resources.cumulativeReservedBytes
        == closed.resources.cumulativeReleasedBytes
    )
    let secondClose = try await session.closeAndDrain()
    #expect(secondClose.state == .closed)
    #expect(secondClose.resources.residentBytes == 0)
    #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try session.resize(to: RenderViewport(columns: 4, rows: 4))
    }
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await session.publish(source)
    }
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }
  }

  @MainActor
  @Test("explicit clear memory pressure and interaction state remain session-owned")
  func explicitLifecycleAndPolicy() async throws {
    let (session, _) = try await makeSession(
      byte: 2,
      viewport: RenderViewport(columns: 8, rows: 8),
      targetActive: false
    )
    let source = try volume(3)
    _ = try await session.publish(source)
    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.policy-interaction.v1", 1)
    )
    let commitment = try session.beginInteraction(interaction)
    #expect(commitment.rungIndex == 0)
    await #expect(throws: RenderingContractError.settledObservationDuringInteraction) {
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }
    let conclusion = try session.concludeInteraction(interaction)
    #expect(conclusion.disposition == .noEvidence)
    let clear = try await session.clearResidentVolume()
    #expect(clear.reason == .explicitClear)
    await #expect(throws: MetalContractError.residentVolumeMissing) {
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }
    _ = try await session.publish(source)
    let pressure = try await session.handleMemoryPressure()
    #expect(pressure?.reason == .memoryPressure)
    let empty = await session.snapshot()
    #expect(empty.residency.state == .empty)
    #expect(empty.residency.lifetimePublicationCount == 2)
    #expect(empty.residency.lifetimeEvictionCount == 2)
    #expect(empty.resources.residentBytes == 0)
    _ = try await session.closeAndDrain()
  }

  @MainActor
  @Test("failed replacement leaves the session empty and pre-submit refusals stay uncounted")
  func failedReplacementStateConsistency() async throws {
    let (session, _) = try await makeSession(
      byte: 3,
      viewport: RenderViewport(columns: 8, rows: 8),
      targetActive: false,
      maximumResidentBytes: 64 * 1_024
    )
    let source = try volume(5)
    _ = try await session.publish(source)
    let oversized = try PH03Fixture.volume(
      dimensions: (32, 32, 32),
      values: Array(repeating: UInt8(6), count: 32 * 32 * 32)
    )
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await session.publish(
        oversized,
        replacementPolicy: .replaceExisting
      )
    }
    let afterReplacement = await session.snapshot()
    #expect(afterReplacement.residency.state == .empty)
    #expect(afterReplacement.residency.residentVolumeCount == 0)
    #expect(afterReplacement.resources.activeReservationCount == 0)
    #expect(afterReplacement.resources.residentBytes == 0)
    #expect(
      afterReplacement.resources.cumulativeReservedBytes
        == afterReplacement.resources.cumulativeReleasedBytes
    )

    await #expect(throws: MetalContractError.residentVolumeMissing) {
      try await session.submit(scene: scene(volume: source), mode: .settled)
    }
    let refusedBeforeSubmission = await session.snapshot()
    #expect(refusedBeforeSubmission.submittedFrameTotal == 0)
    #expect(refusedBeforeSubmission.failedSubmittedFrameTotal == 0)
    _ = try await session.closeAndDrain()
  }

#if os(macOS)
  @MainActor
  @Test("visible physical session records interactive and settled timing on one allocation", .disabled("Superseded by packaged volume-session witnesses requiring actual drawable timestamps"))
  func visiblePhysicalTiming() async throws {
    let application = NSApplication.shared
    let originalPolicy = application.activationPolicy()
    _ = application.setActivationPolicy(.regular)
    application.finishLaunching()
    application.activate()
    defer { _ = application.setActivationPolicy(originalPolicy) }

    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let viewport = try RenderViewport(columns: 32, rows: 32)
    let surface = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.visible-surface.v1", 1)
    )
    let layer = CAMetalLayer()
    let target = try MetalLayerPresentationTarget(
      layer: layer,
      surfaceIdentity: surface,
      viewport: viewport,
      device: device
    )
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 32, height: 32),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    let view = NSView(frame: window.contentView?.bounds ?? .zero)
    view.wantsLayer = true
    view.layer = layer
    layer.frame = view.bounds
    layer.contentsScale = window.backingScaleFactor
    layer.displaySyncEnabled = false
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.displayIfNeeded()
    CATransaction.flush()
    for _ in 0..<20 where !window.occlusionState.contains(.visible) {
      try await Task.sleep(for: .milliseconds(25))
      window.displayIfNeeded()
      CATransaction.flush()
    }
    defer { window.close() }

    let session = try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-session.v1", 1)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-residency.v1", 1)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-ledger.v1", 1)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-authority.v1", 1)
      ),
      policyConfiguration: policy(),
      observationCapacity: 16
    )
    let source = try volume(4)
    _ = try await session.publish(source)
    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.visible-interaction.v1", 1)
    )
    _ = try session.beginInteraction(interaction)

    let interactive: MetalRenderSessionFrameDecision
    do {
      interactive = try await session.submit(
        scene: scene(volume: source),
        mode: .interactive
      )
    } catch let error as MetalContractError
      where !window.occlusionState.contains(.visible)
        && (error == .presentedTimeUnavailable || error == .presentationTimeout)
    {
      let beforeClose = await session.snapshot()
      #expect(beforeClose.residency.lifetimePublicationCount == 1)
      #expect(beforeClose.residency.lifetimeReuseCount == 1)
      let closed = try await session.closeAndDrain()
      #expect(closed.resources.residentBytes == 0)
      return
    }
    guard case .presented(let interactiveObservation) = interactive else {
      Issue.record("The interactive frame was suppressed")
      return
    }
    #expect(interactiveObservation.mode == .interactive)
    #expect(
      interactiveObservation.presentation.transientPhysicalAllocationCount == 4
    )
    #expect(
      interactiveObservation.presentation.transientPhysicalReleaseCount == 4
    )
    #expect(
      interactiveObservation.presentation.transientHighWaterPhysicalAllocationCount == 4
    )
    _ = try session.concludeInteraction(interaction)
    try session.resize(to: RenderViewport(columns: 36, rows: 28))
    let settled = try await session.submit(
      scene: scene(volume: source, cameraOffset: 0.25, colorOffset: 0.1),
      mode: .settled
    )
    guard case .presented(let settledObservation) = settled else {
      Issue.record("The settled frame was suppressed")
      return
    }
    #expect(settledObservation.mode == .settled)
    #expect(settledObservation.presentation.transientPhysicalAllocationCount == 4)
    #expect(settledObservation.presentation.transientPhysicalReleaseCount == 4)
    #expect(
      settledObservation.presentation.transientHighWaterPhysicalAllocationCount == 4
    )

    let evidence = await session.snapshot()
    #expect(evidence.presentedFrameTotal == 2)
    #expect(evidence.presentation.recordedTotal == 2)
    #expect(evidence.retainedTimingObservations.map(\.mode) == [.interactive, .settled])
    #expect(evidence.pacingEstimator.interactive != nil)
    #expect(evidence.pacingEstimator.settled != nil)
    #expect(evidence.residency.lifetimePublicationCount == 1)
    #expect(evidence.residency.lifetimeReuseCount == 2)
    #expect(evidence.residency.livePhysicalAllocationCount == 1)
    #expect(evidence.residency.lifetimePhysicalAllocationCount == 1)
    #expect(evidence.residency.lifetimePhysicalReleaseCount == 0)
    #expect(!evidence.residency.physicalAllocationAccountingViolation)
    // The resident reservation plus the session's block ranges, prepared for
    // the first resident march and reused by the second; both drain at close.
    #expect(evidence.resources.activeReservationCount == 2)
    #expect(session.residentBlockRanges.isAllocated)
    #expect(
      evidence.resources.residentBytes
        == evidence.residency.accountedResidentBytes + session.residentBlockRanges.accountedBytes
    )

    let closed = try await session.closeAndDrain()
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.residency.lifetimePhysicalAllocationCount == 1)
    #expect(closed.residency.lifetimePhysicalReleaseCount == 1)
    #expect(
      closed.resources.cumulativeReservedBytes
        == closed.resources.cumulativeReleasedBytes
    )
  }

  @MainActor
  @Test("visible physical session returns scheduled interactive evidence and on-glass settled evidence", .disabled("Superseded by packaged volume-session witnesses requiring actual drawable timestamps"))
  func visibleScheduledEvidence() async throws {
    let application = NSApplication.shared
    let originalPolicy = application.activationPolicy()
    _ = application.setActivationPolicy(.regular)
    application.finishLaunching()
    application.activate()
    defer { _ = application.setActivationPolicy(originalPolicy) }

    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let viewport = try RenderViewport(columns: 32, rows: 32)
    let surface = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-surface.v1", 1)
    )
    let layer = CAMetalLayer()
    let target = try MetalLayerPresentationTarget(
      layer: layer,
      surfaceIdentity: surface,
      viewport: viewport,
      device: device
    )
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 32, height: 32),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    let view = NSView(frame: window.contentView?.bounds ?? .zero)
    view.wantsLayer = true
    view.layer = layer
    layer.frame = view.bounds
    layer.contentsScale = window.backingScaleFactor
    layer.displaySyncEnabled = false
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.displayIfNeeded()
    CATransaction.flush()
    for _ in 0..<20 where !window.occlusionState.contains(.visible) {
      try await Task.sleep(for: .milliseconds(25))
      window.displayIfNeeded()
      CATransaction.flush()
    }
    defer { window.close() }

    let session = try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-session.v1", 1)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-residency.v1", 1)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-ledger.v1", 1)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-authority.v1", 1)
      ),
      policyConfiguration: policy(interactivePresentationEvidence: .scheduled),
      observationCapacity: 16
    )
    let source = try volume(4)
    _ = try await session.publish(source)
    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.visible-scheduled-interaction.v1", 1)
    )
    _ = try session.beginInteraction(interaction)

    let interactive: MetalRenderSessionFrameDecision
    do {
      interactive = try await session.submit(
        scene: scene(volume: source),
        mode: .interactive
      )
    } catch let error as MetalContractError
      where !window.occlusionState.contains(.visible)
        && (error == .presentedTimeUnavailable || error == .presentationTimeout)
    {
      let beforeClose = await session.snapshot()
      #expect(beforeClose.residency.lifetimePublicationCount == 1)
      #expect(beforeClose.residency.lifetimeReuseCount == 1)
      let closed = try await session.closeAndDrain()
      #expect(closed.resources.residentBytes == 0)
      return
    }
    guard case .presented(let interactiveObservation) = interactive else {
      Issue.record("The interactive frame was suppressed")
      return
    }
    #expect(interactiveObservation.mode == .interactive)
    #expect(interactiveObservation.presentation.presented.evidence == .scheduled)
    #expect(interactiveObservation.timing.evidence == .scheduled)
    // When this host reports the drawable's presented time, the scheduled
    // frame's on-glass instant arrives through the session bound to its
    // generation; embedded test hosts that never report it deliver nothing,
    // never a fabricated instant.
    var onGlass = session.onGlassObservationsSnapshot()
    for _ in 0..<40 where onGlass.isEmpty {
      try await Task.sleep(for: .milliseconds(25))
      onGlass = session.onGlassObservationsSnapshot()
    }
    #expect(onGlass.count <= 1)
    if let first = onGlass.first {
      #expect(first.generation == interactiveObservation.timing.generation)
      #expect(first.instant >= interactiveObservation.presentation.presented.presentedInstant)
    }
    #expect(
      interactiveObservation.presentation.transientPhysicalAllocationCount == 4
    )
    #expect(
      interactiveObservation.presentation.transientPhysicalReleaseCount == 4
    )
    #expect(
      interactiveObservation.presentation.transientHighWaterPhysicalAllocationCount == 4
    )
    _ = try session.concludeInteraction(interaction)
    try session.resize(to: RenderViewport(columns: 36, rows: 28))
    let settled = try await session.submit(
      scene: scene(volume: source, cameraOffset: 0.25, colorOffset: 0.1),
      mode: .settled
    )
    guard case .presented(let settledObservation) = settled else {
      Issue.record("The settled frame was suppressed")
      return
    }
    #expect(settledObservation.mode == .settled)
    #expect(settledObservation.presentation.presented.evidence == .onGlass)
    #expect(settledObservation.timing.evidence == .onGlass)
    #expect(settledObservation.presentation.transientPhysicalAllocationCount == 4)
    #expect(settledObservation.presentation.transientPhysicalReleaseCount == 4)
    #expect(
      settledObservation.presentation.transientHighWaterPhysicalAllocationCount == 4
    )

    let evidence = await session.snapshot()
    #expect(evidence.presentedFrameTotal == 2)
    #expect(evidence.presentation.recordedTotal == 2)
    #expect(evidence.retainedTimingObservations.map(\.mode) == [.interactive, .settled])
    #expect(evidence.pacingEstimator.interactive != nil)
    #expect(evidence.pacingEstimator.settled != nil)
    #expect(evidence.residency.lifetimePublicationCount == 1)
    #expect(evidence.residency.lifetimeReuseCount == 2)
    #expect(evidence.residency.livePhysicalAllocationCount == 1)
    #expect(evidence.residency.lifetimePhysicalAllocationCount == 1)
    #expect(evidence.residency.lifetimePhysicalReleaseCount == 0)
    #expect(!evidence.residency.physicalAllocationAccountingViolation)
    // The resident reservation plus the session's block ranges, prepared for
    // the first resident march and reused by the second; both drain at close.
    #expect(evidence.resources.activeReservationCount == 2)
    #expect(session.residentBlockRanges.isAllocated)
    #expect(
      evidence.resources.residentBytes
        == evidence.residency.accountedResidentBytes + session.residentBlockRanges.accountedBytes
    )

    let closed = try await session.closeAndDrain()
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.residency.lifetimePhysicalAllocationCount == 1)
    #expect(closed.residency.lifetimePhysicalReleaseCount == 1)
    #expect(
      closed.resources.cumulativeReservedBytes
        == closed.resources.cumulativeReleasedBytes
    )
  }
#endif
}

private final class MetalCallbackCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func increment() -> Int {
    lock.lock()
    defer { lock.unlock() }
    value += 1
    return value
  }
}

/// Collects on-glass instants delivered by the executor's observer.
private final class OnGlassProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [RenderPresentedInstant] = []
  func record(_ instant: RenderPresentedInstant) {
    lock.lock()
    values.append(instant)
    lock.unlock()
  }
  func recorded() -> [RenderPresentedInstant] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
  func wait() async -> [RenderPresentedInstant] {
    for _ in 0..<200 {
      let current = recorded()
      if !current.isEmpty {
        try? await Task.sleep(for: .milliseconds(20))
        return recorded()
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return recorded()
  }
}
