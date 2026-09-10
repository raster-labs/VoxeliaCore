// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage

@Suite("Scalar plane direct Metal presentation", .serialized)
struct MetalScalarPlanePresentationTests {
  @Test("all sRGB8 codes survive the compute and actual sRGB attachment path exactly")
  func allCodes() async throws {
    let source = try PH03Fixture.volume(dimensions: (256, 1, 1), values: (0...255).map(UInt8.init))
    let request = try request(source)
    let pixels = try await attachmentPixels(request)
    for index in 0..<256 {
      #expect(Array(pixels[(index * 4)..<(index * 4 + 4)]) == [UInt8(index), UInt8(index), UInt8(index), 255])
    }
  }

  @Test("nearest-even and nearest-away tie selection is uniform across pixel positions")
  func roundingTies() async throws {
    let source = try PH03Fixture.volume(dimensions: (8, 8, 1), values: Array(repeating: 1, count: 64))
    let constant = try ScalarDisplayPipeline(mapping: .lookupTable(.init(
      table: .init(inputOrigin: 0, inputStep: 1, values: [0.3], interpolation: .nearest),
      outputRange: .normalized)))
    for (rounding, expected): (ScalarPlaneOutputRounding, UInt8) in [(.nearestEven, 76), (.nearestAwayFromZero, 77)] {
      let request = try request(source, mapping: .intensity(constant), rounding: rounding)
      let pixels = try await attachmentPixels(request)
      for index in 0..<64 {
        #expect(Array(pixels[(index * 4)..<(index * 4 + 4)]) == [expected, expected, expected, 255])
      }
    }
  }

  @Test("RGB partial coverage and linear background composition compare with the CPU profile")
  func compositedColor() async throws {
    let source = try PH03Fixture.volume(
      dimensions: (2, 2, 1), values: [0, 255, 255, 255],
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
    func channel(_ value: Double) throws -> ScalarDisplayPipeline {
      try .init(mapping: .lookupTable(.init(
        table: .init(inputOrigin: 0, inputStep: 1, values: [value], interpolation: .nearest),
        outputRange: .normalized)))
    }
    let mapping = try ScalarPlaneMapping.rgb(.init(red: channel(0.3), green: channel(0.7), blue: channel(0.5)))
    let request = try request(source, mapping: mapping, partialCoverage: true)
    let observed = try await attachmentPixels(request)
    let cpuRequest = try copy(request, intent: .offscreenReadback)
    let reference = try ReferenceScalarPlaneRenderer.render(
      cpuRequest, budget: .init(maximumPixelCount: 4, maximumSampleCount: 4, maximumWorkingBytes: 512))
    let expected = try (0..<reference.readback.storage.count).map { try reference.readback.storage.byte(at: $0) }
    // This is a fixture-specific Float32 composition bound, not a universal
    // integer-path or DICOM cohort equivalence claim.
    #expect(zip(observed, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    #expect(observed[3] < 255)
  }

  @Test("GPU arithmetic refusal precedes the inactive drawable and preserves retained ownership")
  @MainActor
  func faultBeforeDrawable() async throws {
    let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let bad = try ScalarDisplayPipeline(mapping: .lookupTable(.init(
      table: .init(inputOrigin: -1e20, inputStep: 1e-30, values: [0, 1], interpolation: .linear),
      outputRange: .normalized)))
    let request = try request(source, mapping: .intensity(bad))
    let fixture = try await fixture(request)
    fixture.target.setActive(false)
    await #expect(throws: ScalarPlaneContractError.invalidMappedIntensity) {
      try await submit(request, fixture)
    }
    #expect(await fixture.authority.snapshot().recordedTotal == 0)
    #expect(await fixture.residency.snapshot().activeUseCount == 0)
    try await close(fixture)
  }

  @Test("child-task presentation error releases all transient buffers before the retained source")
  @MainActor
  func refusalUnwind() async throws {
    let source = try PH03Fixture.volume(dimensions: (2, 2, 1), values: [0, 85, 170, 255])
    let request = try request(source)
    let fixture = try await fixture(request)
    fixture.target.setActive(false)
    let task = Task { @MainActor in try await submit(request, fixture) }
    await #expect(throws: MetalContractError.presentationTargetInactive) { try await task.value }
    #expect(await fixture.residency.snapshot().activeUseCount == 0)
    #expect(await fixture.authority.snapshot().recordedTotal == 0)
    try await close(fixture)
  }

  @Test("cancelled work and unsupported output refuse before transient admission")
  @MainActor
  func admissionRefusals() async throws {
    let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let request = try request(source)
    let fixture = try await fixture(request)
    fixture.target.setActive(false)
    let before = await fixture.ledger.snapshot()
    let ticket = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    _ = await fixture.gate.cancelCurrent()
    let decision = try await fixture.executor.executeResidentScalarPlanePresentationFloat32(
      scheduled: .init(ticket: ticket, request: request), residentField: fixture.handle,
      residency: fixture.residency, maximumSampleCount: 1, executionGate: fixture.gate,
      presentationAuthority: fixture.authority, target: fixture.target,
      ledger: fixture.ledger, reservationIdentity: .init(opaqueIdentity: opaque("frame")))
    guard case .executionSuppressed(.explicitlyCancelled) = decision else {
      Issue.record("cancelled plane reached the inactive target")
      return
    }
    await #expect(throws: MetalContractError.unsupportedOutputIntent) {
      try await submit(copy(request, intent: .offscreenReadback), fixture)
    }
    await #expect(throws: MetalContractError.unsupportedOutputProfile) {
      try await submit(copy(request, profile: .displayPremultipliedRGBA16), fixture)
    }
    #expect(await fixture.ledger.snapshot().lifetimeReservationCount == before.lifetimeReservationCount)
    try await close(fixture)
  }

  #if os(macOS)
    @Test("a retained plane completes on glass in an isolated AppKit application")
    func physicalPlanePresentation() throws {
      let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      #if DEBUG
        let configuration = "debug"
      #else
        let configuration = "release"
      #endif
      let directory = root.appendingPathComponent(".build/post-ph12-direct-presentation")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let output = directory.appendingPathComponent("plane-app-probe-\(configuration).json")
      let log = directory.appendingPathComponent("plane-app-probe-\(configuration).runner.log")
      FileManager.default.createFile(atPath: log.path, contents: nil)
      let handle = try FileHandle(forWritingTo: log)
      defer { try? handle.close() }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["python3", root.appendingPathComponent("Tools/plane_presentation_probe.py").path,
        "--configuration", configuration, "--output", output.path]
      process.standardOutput = handle
      process.standardError = handle
      try process.run()
      process.waitUntilExit()
      let diagnostic = try String(contentsOf: log, encoding: .utf8)
      try #require(process.terminationReason == .exit && process.terminationStatus == 0,
        "Isolated plane application failed: \(diagnostic)")
      let record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
      #expect(record["onGlass"] as? Bool == true)
      #expect(record["warmupEvidence"] as? String == "scheduled")
    }
  #endif

  @MainActor
  private struct Fixture {
    let executor: MetalVolumeExecutor
    let ledger: BoundedResourceLedger
    let residency: MetalVolumeResidency
    let handle: MetalResidentScalarFieldHandle
    let gate: LatestWinsExecutionGate
    let authority: RenderPresentationAuthority
    let target: MetalLayerPresentationTarget
    let layer: CAMetalLayer
  }

  @MainActor
  private func fixture(_ request: ScalarPlaneRenderRequest) async throws -> Fixture {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
    let handle = try await residency.publishScalarFieldFloat32(request.sampling.field, values: request.sampling.values)
    let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
    let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
    let layer = CAMetalLayer()
    let target = try MetalLayerPresentationTarget(layer: layer, surfaceIdentity: surface, viewport: request.viewport)
    return try Fixture(executor: executor, ledger: ledger, residency: residency, handle: handle,
      gate: .init(sessionIdentity: session), authority: .init(
        authorityIdentity: .init(opaqueIdentity: opaque("authority")), surfaceIdentity: surface,
        sessionIdentity: session, capacity: 16), target: target, layer: layer)
  }

  @MainActor
  private func submit(_ request: ScalarPlaneRenderRequest, _ fixture: Fixture) async throws -> MetalScalarPlaneDirectPresentationDecision {
    let ticket = try await fixture.gate.submit(workloadIdentity: request.contentIdentity)
    return try await fixture.executor.executeResidentScalarPlanePresentationFloat32(
      scheduled: .init(ticket: ticket, request: request), residentField: fixture.handle,
      residency: fixture.residency, maximumSampleCount: UInt64(request.viewport.pixelCount),
      executionGate: fixture.gate, presentationAuthority: fixture.authority, target: fixture.target,
      ledger: fixture.ledger, reservationIdentity: .init(opaqueIdentity: opaque("frame")))
  }

  @MainActor
  private func close(_ fixture: Fixture) async throws {
    _ = await fixture.gate.close()
    fixture.target.invalidate()
    try await fixture.residency.close()
    let resources = await fixture.ledger.snapshot()
    #expect(resources.residentBytes == 0)
    #expect(resources.activeReservationCount == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    let retained = await fixture.residency.snapshot()
    #expect(retained.livePhysicalAllocationCount == 0)
  }

  private func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.plane-presentation.\(suffix).v1"), canonicalPayload: [1])
  }

  private func ledger() throws -> BoundedResourceLedger {
    try .init(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
      budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
  }

  private func request(_ source: NativeScalarVolume, mapping: ScalarPlaneMapping? = nil,
    rounding: ScalarPlaneOutputRounding = .nearestEven, partialCoverage: Bool = false
  ) throws -> ScalarPlaneRenderRequest {
    try .init(sampling: .init(field: .init(sourceVolume: source), grid: .init(frame: .init(
      origin: .init(x: partialCoverage ? 0.5 : 0, y: partialCoverage ? 0.5 : 0, z: 0),
      xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
      columns: source.layout.dimensions.x, rows: source.layout.dimensions.y, columnSpacing: 1, rowSpacing: 1),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: partialCoverage ? .linear : .nearest, values: .stored, reduction: .mean),
      mapping: mapping ?? .intensity(.init(mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
      mappingColorEncoding: .iecSRGB, coverage: partialCoverage ? .weightedCoverage : .includedOpaque,
      background: .init(red: 0.2, green: 0.4, blue: 0.6, opacity: partialCoverage ? 0.5 : 1),
      outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly, rounding: rounding)
  }

  private func copy(_ request: ScalarPlaneRenderRequest, intent: RenderOutputIntent? = nil,
    profile: RenderOutputProfile? = nil) throws -> ScalarPlaneRenderRequest {
    try .init(sampling: request.sampling, mapping: request.mapping,
      mappingColorEncoding: request.mappingColorEncoding, coverage: request.coverage, background: request.background,
      outputProfile: profile ?? request.outputProfile, outputIntent: intent ?? request.outputIntent, rounding: request.rounding)
  }

  func attachmentPixels(_ request: ScalarPlaneRenderRequest) async throws -> [UInt8] {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let plan = try MetalScalarPlanePlan(request: request, maximumSampleCount: UInt64(request.viewport.pixelCount) + UInt64(try request.masking?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0))
    let bytes = try await executor.modeledScalarPlaneBytes(plan, includingSource: true, ledger: ledger)
    let permit = try await ledger.reserve(.init(opaqueIdentity: opaque("numeric")), requestedBytes: bytes)
    do {
      let result = try await renderAttachment(request, executor, plan, permit)
      try await ledger.release(permit)
      return result
    } catch { try? await ledger.release(permit); throw error }
  }

  private func renderAttachment(_ request: ScalarPlaneRenderRequest, _ executor: MetalVolumeExecutor,
    _ plan: MetalScalarPlanePlan, _ permit: ResourceReservationPermit) async throws -> [UInt8] {
    let frame = try await unsafe executor.renderScalarPlaneFloat32(request: request, plan: plan, permit: permit)
    return try drawAttachment(request, frame)
  }

  private func drawAttachment(_ request: ScalarPlaneRenderRequest,
    _ frame: MetalVolumeExecutor.PreparedPresentationFrame) throws -> [UInt8] {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw MetalContractError.deviceUnavailable }
    let artifact = try MetalShaderAuthority.stagedArtifact()
    let bytes = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
    let library = try device.makeLibrary(data: bytes)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: MetalShaderAuthority.presentationVertexEntryPoint)
    descriptor.fragmentFunction = library.makeFunction(name: MetalShaderAuthority.encodedSRGB8FragmentEntryPoint)
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
    let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
      width: request.viewport.columns, height: request.viewport.rows, mipmapped: false)
    textureDescriptor.usage = .renderTarget
    textureDescriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: textureDescriptor), let command = queue.makeCommandBuffer() else { throw MetalContractError.resourceAllocationFailed }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw MetalContractError.commandEncodingFailed }
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentBuffer(frame.outputBuffer, offset: 0, index: 0)
    encoder.setFragmentBuffer(frame.countBuffer, offset: 0, index: 1)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
    var result = [UInt8](repeating: 0, count: request.viewport.pixelCount * 4)
    unsafe result.withUnsafeMutableBytes { output in
      unsafe texture.getBytes(output.baseAddress!, bytesPerRow: request.viewport.columns * 4,
        from: MTLRegionMake2D(0, 0, request.viewport.columns, request.viewport.rows), mipmapLevel: 0)
    }
    for offset in stride(from: 0, to: result.count, by: 4) { result.swapAt(offset, offset + 2) }
    return result
  }
}
