// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage
@testable import VoxeliaMetal

@MainActor
@Suite("Bounded readback through the shared Metal context", .serialized)
struct MetalContextReadbackTests {
  @Test("repeated readback uses one resident source and yields analytical RGBA values")
  func sharedSourceReadback() async throws {
    let context = try await context()
    let field = try field()
    let handle = try await context.publishScalarFieldFloat32(field, values: .stored)
    let request = try request(field)
    let initial = await context.snapshot()
    var original: ScalarPlaneExecutionResult?
    for _ in 0..<4 {
      let output = try await context.executeScalarPlaneFloat32(request: request, residentField: handle,
        maximumSampleCount: 4, reservationIdentity: .init(opaqueIdentity: identity("frame")))
      #expect(output.residentField == handle)
      #expect(output.residentSourceAllocatedBytes > 0)
      #expect(output.result.requestIdentity == request.contentIdentity)
      #expect(output.result.sourceFieldIdentity == field.fieldIdentity)
      #expect(output.result.accountedSamples == 4)
      guard case .offscreenReadback(let pixels) = output.result.output else {
        Issue.record("readback missing"); return
      }
      #expect(pixels.storage.count == 4 * 4 * 8)
      for (index, value) in [0.0, 64.0 / 255, 128.0 / 255, 1.0].enumerated() {
        for component in 0..<4 {
          let expected = component == 3 ? 1 : value
          #expect(abs(try componentValue(pixels, index * 4 + component) - expected) < 1e-7)
        }
      }
      if let original { #expect(original == output.result) } else { original = output.result }
      let state = await context.snapshot()
      #expect(state.registeredSessionCount == 0 && state.inFlightSourceOperationCount == 0)
      #expect(state.presentationObservers.activeCount == 0)
      #expect(state.residency.lifetimePublicationCount == 1 && state.residency.activeUseCount == 0)
      #expect(state.resources.residentBytes == initial.resources.residentBytes)
      #expect(state.resources.activeReservationCount == initial.resources.activeReservationCount)
    }
    try await drained(context)
  }

  @Test("foreign handles and unsupported or excessive work refuse without allocations")
  func refusals() async throws {
    let context = try await context()
    let foreign = try await self.context(seed: 2)
    let field = try field()
    let local = try await context.publishScalarFieldFloat32(field, values: .stored)
    let other = try await foreign.publishScalarFieldFloat32(field, values: .stored)
    let initial = await context.snapshot()
    await #expect(throws: MetalContractError.residentVolumeForeignHandle) {
      try await context.executeScalarPlaneFloat32(request: request(field), residentField: other,
        maximumSampleCount: 4, reservationIdentity: .init(opaqueIdentity: identity("foreign")))
    }
    await #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
      try await context.executeScalarPlaneFloat32(request: request(field), residentField: local,
        maximumSampleCount: 3, reservationIdentity: .init(opaqueIdentity: identity("samples")))
    }
    await #expect(throws: MetalContractError.unsupportedOutputIntent) {
      try await context.executeScalarPlaneFloat32(request: request(field, intent: .presentationOnly),
        residentField: local, maximumSampleCount: 4,
        reservationIdentity: .init(opaqueIdentity: identity("presentation")))
    }
    let after = await context.snapshot()
    #expect(after.resources == initial.resources)
    #expect(after.inFlightSourceOperationCount == 0 && after.residency.activeUseCount == 0)
    try await drained(foreign)
    try await drained(context)
  }

  @Test("resident storage and readback transient work share one admission ceiling")
  func combinedBudget() async throws {
    let context = try await context(budget: 16 * 1024)
    let field = try field()
    let local = try await context.publishScalarFieldFloat32(field, values: .stored)
    let initial = await context.snapshot()
    #expect(initial.resources.residentBytes == 16 * 1024)
    await #expect(throws: StorageContractError.self) {
      try await context.executeScalarPlaneFloat32(request: request(field), residentField: local,
        maximumSampleCount: 4, reservationIdentity: .init(opaqueIdentity: identity("budget")))
    }
    let after = await context.snapshot()
    #expect(after.resources == initial.resources)
    #expect(after.inFlightSourceOperationCount == 0 && after.residency.activeUseCount == 0)
    try await drained(context)
  }

  @Test("pre-entry cancellation and terminal close cannot create readback work")
  func cancellationAndClose() async throws {
    let context = try await context()
    let field = try field()
    let local = try await context.publishScalarFieldFloat32(field, values: .stored)
    let initial = await context.snapshot()
    let request = try request(field)
    let reservation = try ResourceReservationIdentity(opaqueIdentity: identity("cancel"))
    let task = Task { @MainActor in
      try await context.executeScalarPlaneFloat32(request: request, residentField: local,
        maximumSampleCount: 4, reservationIdentity: reservation)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await context.snapshot().resources == initial.resources)
    try await drained(context)
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await context.executeScalarPlaneFloat32(request: request, residentField: local,
        maximumSampleCount: 4, reservationIdentity: reservation)
    }
    try await drained(context)
  }

  private func context(seed: UInt8 = 1, budget: UInt64 = 4 * 1024 * 1024) async throws -> MetalRenderContext {
    try await .init(residencyIdentity: .init(opaqueIdentity: identity("residency", seed)),
      ledgerIdentity: .init(opaqueIdentity: identity("ledger", seed)),
      resourceBudget: .init(maximumResidentBytes: budget, allocationGranularityBytes: 16 * 1024))
  }

  private func field() throws -> ScalarImageField {
    try .init(sourceVolume: PH03Fixture.volume(dimensions: (2, 2, 1), values: [0, 64, 128, 255]))
  }

  private func request(_ field: ScalarImageField, intent: RenderOutputIntent = .offscreenReadback)
    throws -> ScalarPlaneRenderRequest
  {
    try .init(sampling: .init(field: field, grid: .init(
      frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
        yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
      columns: 2, rows: 2, columnSpacing: 1, rowSpacing: 1),
      depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: .nearest, values: .stored, reduction: .mean),
      displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
      mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 1),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: intent)
  }

  private func componentValue(_ readback: RenderReadback, _ component: Int) throws -> Double {
    var bits: UInt64 = 0
    for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at: component * 8 + byte)) << (byte * 8) }
    return Double(bitPattern: bits)
  }

  private func drained(_ context: MetalRenderContext) async throws {
    let result = try await context.closeAndDrain()
    #expect(result.state == .closed && result.registeredSessionCount == 0)
    #expect(result.inFlightSourceOperationCount == 0 && result.residency.activeUseCount == 0)
    #expect(result.resources.activeReservationCount == 0 && result.resources.residentBytes == 0)
    #expect(result.resources.cumulativeReservedBytes == result.resources.cumulativeReleasedBytes)
    #expect(result.residency.livePhysicalAllocationCount == 0)
  }

  private func identity(_ name: String, _ seed: UInt8 = 1) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.context-readback.\(name).v1"), canonicalPayload: [seed])
  }
}
