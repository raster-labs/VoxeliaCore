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

enum ProbeError: Error { case activationUnavailable, missingResult, invalidHost, suppressed, invalidEvidence, unbalancedResources }

struct ProbeRecord: Codable {
  let onGlass: Bool
  let presentedNanoseconds: UInt64
  let transientAllocations: UInt64
  let transientReleases: UInt64
  let sourcePublications: UInt64
  let recordedFrames: UInt64
  let warmupEvidence: String
  let terminalReservations: Int
  let terminalResidentBytes: UInt64
  let terminalSourceAllocations: Int
  var volumeSession: VolumeSessionEvidence? = nil
  var sharedContext: SharedContextEvidence? = nil
  var raster: RasterPresentationEvidence? = nil
  var pipeline: PipelineRecord? = nil
}

/// A normal AppKit application lifecycle, isolated from Swift Testing's host.
/// The runner calls only public Core APIs and generates its scalar data itself.
@MainActor
final class ProbeDelegate: NSObject, NSApplicationDelegate {
  var result: Result<ProbeRecord, any Error>?
  private var started = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let app = notification.object as? NSApplication else { return }
    app.activate(ignoringOtherApps: true)
    // Create the window before waiting for any activation notification. A
    // windowless launch can otherwise fail to become active at all.
    start(app)
  }

  private func start(_ app: NSApplication) {
    guard !started else { return }
    started = true
    Task { @MainActor in
      do { result = .success(try await Probe.run()) }
      catch { result = .failure(error) }
      stop(app)
    }
  }

  private func stop(_ app: NSApplication) {
    app.stop(nil)
    if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      subtype: 0, data1: 0, data2: 0) { app.postEvent(event, atStart: false) }
  }
}

@main
@MainActor
enum Probe {
  static func main() {
    do {
      // Exercise the executable's failure boundary without starting AppKit or
      // allocating a GPU resource. A test refusal must never become a trap.
      if CommandLine.arguments.contains("--test-failure-reporting") {
        if CommandLine.arguments.last == "presentationTimeout" {
          throw MetalContractError.presentationTimeout
        }
        throw ProbeError.activationUnavailable
      }
      try launch()
    } catch {
      let record = ["status": "failed", "error": String(describing: error)]
      let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
        ?? Data("{\"status\":\"failed\",\"error\":\"reportEncodingFailed\"}".utf8)
      FileHandle.standardOutput.write(data + Data([10]))
      exit(EXIT_FAILURE)
    }
  }

  private static func launch() throws {
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.regular)
    let delegate = ProbeDelegate()
    app.delegate = delegate
    app.run()
    guard let result = delegate.result else { throw ProbeError.missingResult }
    let record = try result.get()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(record) + Data([10]))
  }

  static func run() async throws -> ProbeRecord {
    if CommandLine.arguments.contains("--pipeline") { return try await PipelinePresentationProbe.runWitness() }
    if CommandLine.arguments.contains("--raster") { return try await RasterPresentationProbe.run() }
    if CommandLine.arguments.contains("--shared-context") { return try await SharedContextProbe.run() }
    if CommandLine.arguments.contains("--volume-session") {
      return try await VolumeSessionProbe.run(interactiveEvidence:
        CommandLine.arguments.contains("--scheduled-interaction") ? .scheduled : .onGlass)
    }
    let dimensions = try VolumeDimensions(x: 128, y: 128, z: 1)
    let values = (0..<(128 * 128)).map { UInt8(($0 % 128) * 2) }
    let volume = try NativeScalarVolume(
      storage: .init(copying: values, budget: .init(maximumBytes: values.count)),
      layout: .init(dimensions: dimensions, encoding: .unsignedInteger8, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger8),
      calibration: .identity, polarity: .lowValuesDark,
      geometry: .init(dimensions: dimensions, origin: .init(x: 0, y: 0, z: 0),
        xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
        zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded),
      sourceIdentity: opaque("source"))
    let field = try ScalarImageField(sourceVolume: volume)
    let request = try ScalarPlaneRenderRequest(sampling: .init(field: field,
      grid: .init(frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
        yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
        columns: 128, rows: 128, columnSpacing: 1, rowSpacing: 1),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: .nearest, values: .stored, reduction: .mean),
      displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
      mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 1),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
    let executor = try MetalVolumeExecutor()
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
      budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: opaque("authority")),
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
      // the same public plane operation and explicitly mark that frame scheduled.
      // Only the following strict operation supplies the on-glass witness.
      let warmupTicket = try await gate.submit(workloadIdentity: request.contentIdentity)
      let warmup = try await executor.executeResidentScalarPlanePresentationFloat32(
        scheduled: .init(ticket: warmupTicket, request: request), residentField: handle, residency: residency,
        maximumSampleCount: UInt64(request.viewport.pixelCount), executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: opaque("warmup-frame")), evidence: .scheduled)
      guard case .presented(let warmupObservation) = warmup,
        warmupObservation.presented.evidence == .scheduled,
        warmupObservation.transientPhysicalAllocationCount == 4,
        warmupObservation.transientPhysicalReleaseCount == 4 else { throw ProbeError.invalidEvidence }
      try await Task.sleep(for: .milliseconds(300))
      let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
      let decision = try await executor.executeResidentScalarPlanePresentationFloat32(
        scheduled: .init(ticket: ticket, request: request), residentField: handle, residency: residency,
        maximumSampleCount: UInt64(request.viewport.pixelCount), executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: opaque("frame")))
      guard case .presented(let observation) = decision else { throw ProbeError.suppressed }
      guard observation.presented.evidence == .onGlass,
        observation.presented.presentedInstant.nanoseconds > 0,
        observation.result.requestIdentity == request.contentIdentity,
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
        terminalSourceAllocations: retained.livePhysicalAllocationCount)
    } catch {
      _ = await gate.close()
      target.invalidate()
      _ = try? await residency.close()
      throw error
    }
  }

  static func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.plane-app-probe.\(suffix).v1"), canonicalPayload: [1])
  }
}
