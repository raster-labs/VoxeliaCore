// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import MetalKit
import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

#if !os(macOS)
  #error("The presentation probe requires macOS AppKit.")
#endif
#if !arch(arm64)
  #error("The presentation probe requires Apple Silicon ARM64.")
#endif

struct RasterPresentationEvidence: Codable {
  let rowCount: Int
  let distinctRowOrigins: Bool
  let sourceBindingsMatched: Bool
  let actualGeometryIdentityRetained: Bool
}

/// Independent curved-row fixture using the same packaged native host protocol.
@MainActor
enum RasterPresentationProbe {
  static func run() async throws -> ProbeRecord {
    let dimensions = try VolumeDimensions(x: 32, y: 32, z: 32)
    let values = (0..<dimensions.voxelCount).map { UInt8(($0 % 32) * 8) }
    let volume = try NativeScalarVolume(
      storage: .init(copying: values, budget: .init(maximumBytes: values.count)),
      layout: .init(dimensions: dimensions, encoding: .unsignedInteger8, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger8),
      calibration: .identity, polarity: .lowValuesDark,
      geometry: .init(dimensions: dimensions, origin: .init(x: 0, y: 0, z: 0),
        xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
        zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded),
      sourceIdentity: Probe.opaque("raster-source"))
    let field = try ScalarImageField(sourceVolume: volume)
    let frames = try (0..<128).map { row in
      try CartesianFrame3D(origin: .init(x: 4 + 2*sin(Double(row)/16), y: 4 + Double(row)/8,
        z: 12 + 2*cos(Double(row)/16)), xAxis: .init(x: 1, y: 0, z: 0),
        yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }
    let geometry = try ScalarSamplingRows(frames: frames, columns: 128, columnSpacing: 0.125, maximumRowCount: 128)
    let request = try ScalarRasterRenderRequest(sampling: .init(field: field, geometry: .rows(geometry),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: .linear, values: .stored, reduction: .mean),
      displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
      mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 1),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
    let executor = try MetalVolumeExecutor()
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: Probe.opaque("ledger")),
      budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: Probe.opaque("residency")), ledger: ledger)
    let session = try ExecutionSessionIdentity(opaqueIdentity: Probe.opaque("session"))
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: Probe.opaque("surface"))
    let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: Probe.opaque("authority")),
      surfaceIdentity: surface, sessionIdentity: session, capacity: 8)
    guard let screen = NSScreen.main else { throw ProbeError.invalidHost }
    let window = NSWindow(contentRect: .init(x: screen.visibleFrame.midX - 64,
      y: screen.visibleFrame.midY - 64, width: 128, height: 128),
      styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
    window.title = "Voxelia synthetic display check"
    window.level = .floating
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    let view = MTKView(frame: window.contentView?.bounds ?? .zero)
    view.isPaused = true
    view.enableSetNeedsDisplay = false
    view.autoResizeDrawable = false
    guard let layer = view.layer as? CAMetalLayer else { throw ProbeError.invalidHost }
    let target = try MetalLayerPresentationTarget(layer: layer, surfaceIdentity: surface, viewport: request.viewport)
    layer.frame = view.bounds
    layer.contentsScale = window.backingScaleFactor
    layer.displaySyncEnabled = true
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.displayIfNeeded()
    CATransaction.flush()
    defer { window.close() }
    // Let the normal application run loop commit the newly hosted layer before
    // requesting its first drawable. This is host setup, not display evidence.
    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(20))
      window.displayIfNeeded()
      CATransaction.flush()
    }
    let host = ["visible": window.occlusionState.contains(.visible),
      "active": NSApplication.shared.isActive, "transaction": layer.presentsWithTransaction,
      "displaySync": layer.displaySyncEnabled, "hidden": layer.isHidden]
    FileHandle.standardError.write(try JSONSerialization.data(withJSONObject: host, options: [.sortedKeys]) + Data([10]))
    do {
      let handle = try await residency.publishScalarFieldFloat32(field, values: .stored)
      // A newly attached surface can drop its first drawable. Warm it through
      // the same public raster operation and explicitly mark that frame scheduled.
      // Only the following strict operation supplies the on-glass witness.
      let warmupTicket = try await gate.submit(workloadIdentity: request.contentIdentity)
      let warmup = try await executor.executeResidentScalarRasterPresentationFloat32(
        scheduled: .init(ticket: warmupTicket, request: request), residentField: handle, residency: residency,
        maximumSampleCount: UInt64(request.viewport.pixelCount), executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: Probe.opaque("warmup-frame")), evidence: .scheduled)
      guard case .presented(let warmupObservation) = warmup,
        warmupObservation.presented.evidence == .scheduled,
        warmupObservation.transientPhysicalAllocationCount == 4,
        warmupObservation.transientPhysicalReleaseCount == 4 else { throw ProbeError.invalidEvidence }
      try await Task.sleep(for: .milliseconds(300))
      let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
      let decision = try await executor.executeResidentScalarRasterPresentationFloat32(
        scheduled: .init(ticket: ticket, request: request), residentField: handle, residency: residency,
        maximumSampleCount: UInt64(request.viewport.pixelCount), executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: Probe.opaque("frame")))
      guard case .presented(let observation) = decision else { throw ProbeError.suppressed }
      guard observation.presented.evidence == .onGlass,
        observation.presented.presentedInstant.nanoseconds > 0,
        observation.result.requestIdentity == request.contentIdentity,
        observation.result.samplingIdentity == request.sampling.contentIdentity,
        observation.result.sourceFieldIdentity == field.fieldIdentity,
        observation.result.output == .presentationCompleted,
        observation.transientPhysicalAllocationCount == 4,
        observation.transientPhysicalReleaseCount == 4 else { throw ProbeError.invalidEvidence }
      _ = await gate.close()
      target.invalidate()
      try await residency.close()
      let resources = await ledger.snapshot()
      let retained = await residency.snapshot()
      let presentation = await authority.snapshot()
      guard resources.activeReservationCount == 0, resources.residentBytes == 0,
        resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes,
        retained.livePhysicalAllocationCount == 0, retained.lifetimePublicationCount == 1,
        presentation.recordedTotal == 2 else { throw ProbeError.unbalancedResources }
      return ProbeRecord(onGlass: true, presentedNanoseconds: observation.presented.presentedInstant.nanoseconds,
        transientAllocations: observation.transientPhysicalAllocationCount,
        transientReleases: observation.transientPhysicalReleaseCount,
        sourcePublications: retained.lifetimePublicationCount, recordedFrames: presentation.recordedTotal,
        warmupEvidence: "scheduled",
        terminalReservations: resources.activeReservationCount, terminalResidentBytes: resources.residentBytes,
        terminalSourceAllocations: retained.livePhysicalAllocationCount,
        raster: .init(rowCount: geometry.rows, distinctRowOrigins: Set(frames.map(\.origin)).count == 128,
          sourceBindingsMatched: observation.result.sourceFieldIdentity == field.fieldIdentity,
          actualGeometryIdentityRetained: observation.result.samplingIdentity == request.sampling.contentIdentity))
    } catch {
      _ = await gate.close()
      target.invalidate()
      _ = try? await residency.close()
      throw error
    }
  }

}
