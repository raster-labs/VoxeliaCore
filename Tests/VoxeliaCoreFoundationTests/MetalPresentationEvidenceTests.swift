// SPDX-License-Identifier: MIT

import Testing
import Foundation
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage

@Suite("Actual Metal presentation evidence", .serialized)
struct MetalPresentationEvidenceTests {
  #if os(macOS)
    @Test("a packaged session proves actual interactive and resized settled presentation")
    func physicalStrictSession() throws {
      try runProbe("volume-strict")
      try runProbe("shared-context")
    }

    @Test("a packaged session separates scheduled interaction from actual display and settled evidence")
    func physicalScheduledSession() throws {
      try runProbe("volume-scheduled")
    }

    private func runProbe(_ scenario: String) throws {
      let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      #if DEBUG
        let configuration = "debug"
      #else
        let configuration = "release"
      #endif
      let directory = root.appendingPathComponent(".build/post-ph12-direct-presentation")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let output = directory.appendingPathComponent("\(scenario)-\(configuration).json")
      let log = directory.appendingPathComponent("\(scenario)-\(configuration).runner.log")
      _ = FileManager.default.createFile(atPath: log.path, contents: nil)
      let handle = try FileHandle(forWritingTo: log)
      defer { try? handle.close() }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["python3", root.appendingPathComponent("Tools/plane_presentation_probe.py").path,
        "--configuration", configuration, "--scenario", scenario, "--output", output.path]
      process.standardOutput = handle
      process.standardError = handle
      try process.run()
      process.waitUntilExit()
      let diagnostic = try String(contentsOf: log, encoding: .utf8)
      try #require(process.terminationReason == .exit && process.terminationStatus == 0,
        "Packaged volume session failed: \(diagnostic)")
      let record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
      #expect(record["onGlass"] as? Bool == true)
    }
  #endif

  @Test("generation two without a hosted surface cannot fabricate on-glass evidence")
  @MainActor
  func unhostedSuccessorRefuses() async throws {
    try await unhosted(evidence: .onGlass)
  }

  @Test("explicit scheduled evidence remains available without a display timestamp")
  @MainActor
  func explicitlyScheduled() async throws {
    try await unhosted(evidence: .scheduled)
  }

  @MainActor
  private func unhosted(evidence: RenderPresentationEvidence) async throws {
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 32, 64, 96, 128, 160, 192, 255])
    let request = try RenderRequest(scene: .init(volume: volume,
      camera: .init(nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
        columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
        viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2),
      transferFunction: .init(controlPoints: [
        .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
        .init(scalar: 255, value: .init(red: 1, green: 0.5, blue: 0.25, opacity: 0.9))]),
      background: .init(red: 0, green: 0, blue: 0, opacity: 1)),
      viewport: .init(columns: 4, rows: 4),
      quality: .init(sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 16,
        maximumSamplesPerRay: 4, maximumTotalSamples: 64),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
    let executor = try MetalVolumeExecutor()
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
      budget: .init(maximumResidentBytes: 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
    let handle = try await residency.publish(volume)
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let gate = LatestWinsExecutionGate(sessionIdentity: session)
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: surface, viewport: request.viewport)
    let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: opaque("authority")),
      surfaceIdentity: surface, sessionIdentity: session, capacity: 8)
    // No first drawable is needed to reproduce the old generation fallback.
    _ = try await gate.submit(workloadIdentity: request.contentIdentity)
    let ticket = try await gate.submit(workloadIdentity: request.contentIdentity)
    let task = Task { @MainActor in
      try await executor.executeResidentPresentation(scheduled: .init(ticket: ticket, request: request),
        residentVolume: handle, residency: residency, executionGate: gate,
        presentationAuthority: authority, target: target, ledger: ledger,
        reservationIdentity: .init(opaqueIdentity: opaque("frame")), evidence: evidence)
    }
    if evidence == .onGlass {
      await #expect(throws: MetalContractError.presentationTimeout) { try await task.value }
      #expect(await authority.snapshot().recordedTotal == 0)
    } else {
      let decision = try await task.value
      guard case .presented(let observation) = decision else {
        Issue.record("explicit scheduled frame was suppressed")
        return
      }
      #expect(observation.presented.evidence == .scheduled)
      #expect(observation.transientPhysicalAllocationCount == 4)
      #expect(observation.transientPhysicalReleaseCount == 4)
      #expect(await authority.snapshot().recordedTotal == 1)
    }
    #expect(await residency.snapshot().activeUseCount == 0)
    _ = await gate.close()
    target.invalidate()
    try await residency.close()
    let resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0)
    #expect(resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    #expect(await residency.snapshot().livePhysicalAllocationCount == 0)
  }

  private func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.actual-evidence.\(suffix).v1"), canonicalPayload: [1])
  }
}
