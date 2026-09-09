// SPDX-License-Identifier: MIT

import AppKit
import MetalKit
import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

#if !os(macOS) || !arch(arm64)
  #error("The session probe requires macOS on Apple Silicon.")
#endif

struct VolumeSessionEvidence: Codable {
  let interactiveEvidence: String
  let actualInteractiveTimestamp: Bool
  let settledEvidence: String
  let requestedEvidencePreserved: Bool
  let resizePreservedSource: Bool
  let everyFrameReleasedFourBuffers: Bool
}

@MainActor
enum VolumeSessionProbe {
  static func run(interactiveEvidence: RenderPresentationEvidence) async throws -> ProbeRecord {
    let viewport = try RenderViewport(columns: 32, rows: 32)
    guard let screen = NSScreen.main else { throw ProbeError.invalidHost }
    let window = NSWindow(contentRect: .init(x: screen.visibleFrame.midX - 64,
      y: screen.visibleFrame.midY - 64, width: 128, height: 128),
      styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
    window.title = "Voxelia synthetic volume display check"
    window.level = .floating
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    let view = MTKView(frame: window.contentView?.bounds ?? .zero)
    view.isPaused = true
    view.enableSetNeedsDisplay = false
    view.autoResizeDrawable = false
    guard let layer = view.layer as? CAMetalLayer else { throw ProbeError.invalidHost }
    let target = try MetalLayerPresentationTarget(layer: layer,
      surfaceIdentity: .init(opaqueIdentity: Probe.opaque("volume-surface")), viewport: viewport)
    layer.frame = view.bounds
    layer.contentsScale = window.backingScaleFactor
    layer.displaySyncEnabled = true
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.displayIfNeeded()
    CATransaction.flush()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(200))
    let session = try await MetalRenderSession(target: target,
      sessionIdentity: .init(opaqueIdentity: Probe.opaque("volume-session")),
      residencyIdentity: .init(opaqueIdentity: Probe.opaque("volume-residency")),
      ledgerIdentity: .init(opaqueIdentity: Probe.opaque("volume-ledger")),
      resourceBudget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024),
      presentationAuthorityIdentity: .init(opaqueIdentity: Probe.opaque("volume-authority")),
      policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
        maximumPixelCount: 4096, maximumSamplesPerRay: 16, maximumTotalSamples: 65536)],
        interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
        promotionEvidenceCount: 2, initialRungIndex: 0, interactivePresentationEvidence: interactiveEvidence),
      observationCapacity: 16)
    do {
      let volume = try source()
      _ = try await session.publish(volume)
      let initial = try scene(volume)
      // A warmup is an explicit scheduled frame, including when using settled
      // quality. It can never satisfy either actual-timestamp assertion below.
      let warmup = try presented(await session.submit(scene: initial, mode: .settled, presentationEvidence: .scheduled))
      try await Task.sleep(for: .milliseconds(300))
      let interaction = try RenderPolicyInteractionIdentity(opaqueIdentity: Probe.opaque("volume-interaction"))
      _ = try session.beginInteraction(interaction)
      let interactive = try presented(await session.submit(scene: initial, mode: .interactive))
      guard interactive.presentation.presented.evidence == interactiveEvidence else { throw ProbeError.invalidEvidence }
      var actualInteractive = interactive.presentation.presented.evidence == .onGlass
        && interactive.presentation.presented.presentedInstant.nanoseconds > 0
      if interactiveEvidence == .scheduled {
        for _ in 0..<80 where !actualInteractive {
          actualInteractive = session.onGlassObservationsSnapshot().contains {
            $0.generation == interactive.timing.generation && $0.instant.nanoseconds > 0
          }
          if !actualInteractive { try await Task.sleep(for: .milliseconds(25)) }
        }
      }
      guard actualInteractive else { throw ProbeError.invalidEvidence }
      _ = try session.concludeInteraction(interaction)
      try session.resize(to: .init(columns: 36, rows: 28))
      let changed = try scene(volume, cameraOffset: 0.25, colorOffset: 0.1)
      let resizeWarmup = try presented(await session.submit(scene: changed, mode: .settled, presentationEvidence: .scheduled))
      try await Task.sleep(for: .milliseconds(300))
      let settled = try presented(await session.submit(scene: changed, mode: .settled))
      guard settled.presentation.presented.evidence == .onGlass,
        settled.timing.evidence == .onGlass,
        settled.presentation.presented.presentedInstant.nanoseconds > 0,
        settled.presentation.result.viewport == target.descriptor.viewport,
        settled.presentation.result.sceneIdentity == changed.contentIdentity else { throw ProbeError.invalidEvidence }
      let beforeClose = await session.snapshot()
      let expectedEvidence: [RenderPresentationEvidence] = [.scheduled, interactiveEvidence, .scheduled, .onGlass]
      let frames: [MetalRenderSessionFrameObservation] = [warmup, interactive, resizeWarmup, settled]
      let allReleased = frames.allSatisfy(releasedFourBuffers)
      let sourcePreserved = beforeClose.residency.lifetimePublicationCount == 1
        && beforeClose.residency.lifetimeReuseCount == 4
        && beforeClose.residency.livePhysicalAllocationCount == 1
      let evidencePreserved = beforeClose.retainedTimingObservations.map(\.evidence) == expectedEvidence
      guard allReleased, sourcePreserved, evidencePreserved,
        beforeClose.submittedFrameTotal == 4, beforeClose.presentedFrameTotal == 4,
        beforeClose.presentation.recordedTotal == 4,
        beforeClose.failedSubmittedFrameTotal == 0,
        beforeClose.pacingEstimator.interactive != nil, beforeClose.pacingEstimator.settled != nil,
        session.residentBlockRanges.isAllocated,
        beforeClose.resources.activeReservationCount == 2,
        beforeClose.resources.residentBytes == beforeClose.residency.accountedResidentBytes + session.residentBlockRanges.accountedBytes
      else { throw ProbeError.unbalancedResources }
      let closed = try await session.closeAndDrain()
      let secondClose = try await session.closeAndDrain()
      guard closed.resources.residentBytes == 0, closed.resources.activeReservationCount == 0,
        closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes,
        closed.residency.livePhysicalAllocationCount == 0, secondClose.state == .closed
      else { throw ProbeError.unbalancedResources }
      return ProbeRecord(onGlass: true,
        presentedNanoseconds: settled.presentation.presented.presentedInstant.nanoseconds,
        transientAllocations: settled.presentation.transientPhysicalAllocationCount,
        transientReleases: settled.presentation.transientPhysicalReleaseCount,
        sourcePublications: closed.residency.lifetimePublicationCount,
        recordedFrames: closed.presentation.recordedTotal, warmupEvidence: "scheduled",
        terminalReservations: closed.resources.activeReservationCount,
        terminalResidentBytes: closed.resources.residentBytes,
        terminalSourceAllocations: closed.residency.livePhysicalAllocationCount,
        volumeSession: .init(interactiveEvidence: interactiveEvidence.rawValue,
          actualInteractiveTimestamp: actualInteractive, settledEvidence: "onGlass",
          requestedEvidencePreserved: evidencePreserved, resizePreservedSource: sourcePreserved,
          everyFrameReleasedFourBuffers: allReleased))
    } catch {
      _ = try? await session.closeAndDrain()
      throw error
    }
  }

  private static func presented(_ decision: MetalRenderSessionFrameDecision) throws -> MetalRenderSessionFrameObservation {
    guard case .presented(let observation) = decision else { throw ProbeError.suppressed }
    return observation
  }

  private static func releasedFourBuffers(_ frame: MetalRenderSessionFrameObservation) -> Bool {
    let presentation = frame.presentation
    return presentation.transientPhysicalAllocationCount == 4
      && presentation.transientPhysicalReleaseCount == 4
      && presentation.transientHighWaterPhysicalAllocationCount == 4
  }

  private static func source() throws -> NativeScalarVolume {
    let dimensions = try VolumeDimensions(x: 8, y: 8, z: 8)
    let values = (0..<512).map { UInt8(truncatingIfNeeded: $0) }
    return try .init(storage: .init(copying: values, budget: .init(maximumBytes: 512)),
      layout: .init(dimensions: dimensions, encoding: .unsignedInteger8, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger8),
      calibration: .identity, polarity: .lowValuesDark,
      geometry: .init(dimensions: dimensions, origin: .init(x: 0, y: 0, z: 0),
        xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
        zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded),
      sourceIdentity: Probe.opaque("volume-source"))
  }

  private static func scene(_ source: NativeScalarVolume, cameraOffset: Double = 0, colorOffset: Double = 0) throws -> RenderScene {
    try .init(volume: source,
      camera: .init(nearPlaneOrigin: .init(x: cameraOffset, y: 0, z: -0.5),
        columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
        viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 0.25, rowSpacing: 0.25, depth: 8),
      transferFunction: .init(controlPoints: [
        .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
        .init(scalar: 255, value: .init(red: 0.8, green: 0.4 + colorOffset, blue: 0.2, opacity: 0.9))]),
      background: .init(red: 0, green: 0, blue: 0, opacity: 1))
  }
}
