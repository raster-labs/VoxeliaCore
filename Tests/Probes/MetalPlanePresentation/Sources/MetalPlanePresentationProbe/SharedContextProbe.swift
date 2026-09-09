// SPDX-License-Identifier: MIT

import AppKit
import MetalKit
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

struct IdleResumeEvidence: Codable {
  let idleMilliseconds: UInt64
  let resumeNanoseconds: UInt64
  let gpuPresentationNanoseconds: UInt64
}

struct SharedContextEvidence: Codable {
  let firstViewNanoseconds: UInt64
  let secondViewNanoseconds: UInt64
  let survivingViewNanoseconds: UInt64
  let sourceAllocationsBeforeClose: Int
  let observersAfterFirstClose: Int
  let observersAfterContextClose: Int
  let sessionsAfterContextClose: Int
  let everyFrameReleasedFourBuffers: Bool
  var idleResume: IdleResumeEvidence? = nil
}

@MainActor
enum SharedContextProbe {
  static func run() async throws -> ProbeRecord {
    let context = try await MetalRenderContext(
      residencyIdentity: .init(opaqueIdentity: Probe.opaque("shared-residency")),
      ledgerIdentity: .init(opaqueIdentity: Probe.opaque("shared-ledger")),
      resourceBudget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    var windows: [NSWindow] = []
    defer { for window in windows { window.close() } }
    do {
      let viewport = try RenderViewport(columns: 16, rows: 16)
      var sessions: [MetalRenderSession] = []
      for index in 0..<2 {
        guard let screen = NSScreen.main else { throw ProbeError.invalidHost }
        let window = NSWindow(contentRect: .init(x: screen.visibleFrame.midX - 136 + Double(index * 140),
          y: screen.visibleFrame.midY - 64, width: 128, height: 128), styleMask: [.titled],
          backing: .buffered, defer: false, screen: screen)
        window.title = "Voxelia shared view \(index + 1)"
        window.level = .floating
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        windows.append(window)
        let view = MTKView(frame: window.contentView?.bounds ?? .zero)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        guard let layer = view.layer as? CAMetalLayer else { throw ProbeError.invalidHost }
        let target = try MetalLayerPresentationTarget(layer: layer,
          surfaceIdentity: .init(opaqueIdentity: Probe.opaque("shared-surface-\(index)")), viewport: viewport)
        layer.frame = view.bounds
        layer.contentsScale = window.backingScaleFactor
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let session = try context.makeSession(target: target,
          sessionIdentity: .init(opaqueIdentity: Probe.opaque("shared-session-\(index)")),
          presentationAuthorityIdentity: .init(opaqueIdentity: Probe.opaque("shared-authority-\(index)")),
          policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
            maximumPixelCount: 256, maximumSamplesPerRay: 1, maximumTotalSamples: 256)],
            interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
            promotionEvidenceCount: 2, initialRungIndex: 0))
        sessions.append(session)
      }
      CATransaction.flush()
      try await Task.sleep(for: .milliseconds(200))
      let dimensions = try VolumeDimensions(x: 2, y: 2, z: 1)
      let source = try NativeScalarVolume(storage: .init(copying: [0, 85, 170, 255], budget: .init(maximumBytes: 4)),
        layout: .init(dimensions: dimensions, encoding: .unsignedInteger8, components: [.scalar]),
        byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger8), calibration: .identity,
        polarity: .lowValuesDark, geometry: .init(dimensions: dimensions, origin: .init(x: 0, y: 0, z: 0),
          xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
          zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded),
        sourceIdentity: Probe.opaque("shared-source"))
      let field = try ScalarImageField(sourceVolume: source)
      let resident = try await context.publishScalarFieldFloat32(field, values: .stored)
      let request = try ScalarPlaneRenderRequest(sampling: .init(field: field, grid: .init(
        frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
          yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
        columns: 16, rows: 16, columnSpacing: 0.1, rowSpacing: 0.1),
        depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .nearest,
        values: .stored, reduction: .mean),
        displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
        mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
        background: .init(red: 0, green: 0, blue: 0, opacity: 1),
        outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
      var frames: [MetalScalarPlaneDirectPresentationObservation] = []
      var instants: [UInt64] = []
      for session in sessions {
        frames.append(try await render(session, request, resident, evidence: .scheduled))
        try await Task.sleep(for: .milliseconds(300))
        let displayed = try await render(session, request, resident, evidence: .onGlass)
        frames.append(displayed)
        instants.append(displayed.presented.presentedInstant.nanoseconds)
      }
      let idleResume = CommandLine.arguments.contains("--idle-resume")
      if idleResume {
        try await Task.sleep(for: .seconds(4))
      }
      let resumeStart = DispatchTime.now().uptimeNanoseconds
      let firstClose = try await sessions[0].closeAndDrain()
      let survivor = try await render(sessions[1], request, resident, evidence: .onGlass)
      let resumeElapsed = DispatchTime.now().uptimeNanoseconds - resumeStart
      frames.append(survivor)
      let beforeClose = await context.snapshot()
      let recorded = firstClose.presentation.recordedTotal + (await sessions[1].snapshot()).presentation.recordedTotal
      let allReleased = frames.allSatisfy {
        $0.transientPhysicalAllocationCount == 4 && $0.transientPhysicalReleaseCount == 4
      }
      guard allReleased, recorded == 5, beforeClose.registeredSessionCount == 1,
        beforeClose.residency.lifetimePublicationCount == 1, beforeClose.residency.lifetimeReuseCount == 5,
        beforeClose.residency.livePhysicalAllocationCount == 1,
        firstClose.presentationObservers.activeCount == 0 else { throw ProbeError.unbalancedResources }
      let closed = try await context.closeAndDrain()
      guard closed.registeredSessionCount == 0, closed.presentationObservers.activeCount == 0,
        closed.resources.activeReservationCount == 0, closed.resources.residentBytes == 0,
        closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes,
        closed.residency.livePhysicalAllocationCount == 0 else { throw ProbeError.unbalancedResources }
      return ProbeRecord(onGlass: true, presentedNanoseconds: survivor.presented.presentedInstant.nanoseconds,
        transientAllocations: survivor.transientPhysicalAllocationCount,
        transientReleases: survivor.transientPhysicalReleaseCount,
        sourcePublications: closed.residency.lifetimePublicationCount, recordedFrames: recorded,
        warmupEvidence: "scheduled", terminalReservations: closed.resources.activeReservationCount,
        terminalResidentBytes: closed.resources.residentBytes,
        terminalSourceAllocations: closed.residency.livePhysicalAllocationCount,
        sharedContext: .init(firstViewNanoseconds: instants[0], secondViewNanoseconds: instants[1],
          survivingViewNanoseconds: survivor.presented.presentedInstant.nanoseconds,
          sourceAllocationsBeforeClose: beforeClose.residency.livePhysicalAllocationCount,
          observersAfterFirstClose: firstClose.presentationObservers.activeCount,
          observersAfterContextClose: closed.presentationObservers.activeCount,
          sessionsAfterContextClose: closed.registeredSessionCount, everyFrameReleasedFourBuffers: allReleased,
          idleResume: idleResume ? .init(idleMilliseconds: 4_000, resumeNanoseconds: resumeElapsed,
            gpuPresentationNanoseconds: survivor.gpuPresentationDuration.nanoseconds) : nil))
    } catch {
      _ = try? await context.closeAndDrain()
      throw error
    }
  }

  private static func render(_ session: MetalRenderSession, _ request: ScalarPlaneRenderRequest,
    _ resident: MetalResidentScalarFieldHandle, evidence: RenderPresentationEvidence
  ) async throws -> MetalScalarPlaneDirectPresentationObservation {
    guard case .presented(let result) = try await session.submit(plane: request,
      residentField: resident, maximumSampleCount: 256, presentationEvidence: evidence)
    else { throw ProbeError.suppressed }
    guard result.presented.evidence == evidence,
      result.presented.presentedInstant.nanoseconds > 0 else { throw ProbeError.invalidEvidence }
    return result
  }
}
