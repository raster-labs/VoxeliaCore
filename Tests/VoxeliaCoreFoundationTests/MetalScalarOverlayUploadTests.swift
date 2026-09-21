// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage
import VoxeliaSpatial
@testable import VoxeliaMetal

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif

struct MetalScalarOverlayUploadTests {
  @Test("overlay coordinate packets preserve exact ties, support rims, layer depth and relocation")
  func coordinatePacket() throws {
    let positions = [(-0.5).nextDown, -0.5, 0.5.nextDown, 0.5, 2.5, 2.5.nextUp]
    let frames = try positions.map { x in
      try CartesianFrame3D(origin: .init(x: x, y: 0, z: 0),
        xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }
    let geometry = ScalarSamplingGeometry.rows(try .init(frames: frames, columns: 1,
      columnSpacing: 1, maximumRowCount: 6))
    let overlays = try stack([layer(bits: 3, blue: false, depth: 0), layer(bits: 3, blue: true, depth: 2)])
    let plan = try MetalScalarOverlayPlan(overlays, geometry: geometry,
      maximumDataBytes: 13, maximumCoordinateBytes: 48)
    #expect(plan.source.entries.count == 1 && plan.coordinateWordCount == 12)
    #expect(plan.controls[0] == SIMD4(3, 1, 1, 0x100))
    #expect(plan.controls[1] == SIMD4(0, 12, 0, 0))
    #expect(plan.controls[4] == SIMD4(0, 12, 6, 0))
    #expect(plan.vectors[0] == SIMD4(50, 100, 0, 1))
    #expect(plan.vectors[2] == SIMD4(25, 100, 0, 1))
    let relocated = try plan.relocatedControls(startWord: 1)
    #expect(relocated[1].z == 1 && relocated[4].z == 7)
    #expect(throws: MetalContractError.resourceSizeOverflow) {
      try MetalScalarOverlayPlan(overlays, geometry: geometry, maximumDataBytes: 13, maximumCoordinateBytes: 47)
    }
    #expect(throws: MetalContractError.resourceSizeOverflow) { try plan.relocatedControls(startWord: Int.max) }
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 56, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    unsafe buffer.contents().initializeMemory(as: UInt8.self, repeating: 0xA5, count: 56)
    try unsafe plan.fillCoordinates(buffer, startWord: 1)
    let words = unsafe buffer.contents().bindMemory(to: UInt32.self, capacity: 14)
    let expected: [UInt32] = [.max, 0, 0, 1, 2, .max] + Array(repeating: .max, count: 6)
    for (index, value) in expected.enumerated() { #expect(unsafe words[index + 1] == value) }
    #expect(unsafe words[0] == 0xA5A5A5A5 && words[13] == 0xA5A5A5A5)
    #expect(throws: MetalContractError.resourceAllocationFailed) { try unsafe plan.fillCoordinates(buffer, startWord: 3) }
  }

  @Test("overlay residency shares publication, enforces capacity/bindings and revokes generations")
  func residentLifecycle() async throws {
    let executor = try MetalVolumeExecutor()
    let identity = VoxeliaOpaqueIdentity(domain: try .init("voxelia.tests.overlay-residency.v1"),
      canonicalPayload: [1])
    let ledger = BoundedResourceLedger(ledgerIdentity: try .init(opaqueIdentity: identity),
      budget: try .init(maximumResidentBytes: 16384, allocationGranularityBytes: 16384))
    let residency = await executor.makeVolumeResidency(identity: try .init(opaqueIdentity: identity), ledger: ledger)
    let overlays = try stack([layer(bits: 7, blue: false, depth: 0)])
    let restyled = try stack([layer(bits: 7, blue: true, depth: 2)])
    let changed = try stack([layer(bits: 3, blue: false, depth: 0)])
    let source = try MetalScalarOverlaySource(overlays, maximumByteCount: 13)
    let other = try MetalScalarOverlaySource(changed, maximumByteCount: 13)
    let prospective = try await residency.preflightScalarOverlayData(overlays, maximumByteCount: 13)
    #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    let handle = try await residency.publishScalarOverlayData(overlays, maximumByteCount: 13)
    #expect(try await residency.publishScalarOverlayData(restyled, maximumByteCount: 13) == handle)
    let snapshot = await residency.snapshot()
    #expect(snapshot.residentScalarOverlayDataCount == 1)
    #expect(snapshot.lifetimePhysicalAllocationCount == 1)
    #expect(snapshot.accountedResidentBytes == prospective.accountedBytes)
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await residency.publishScalarOverlayData(changed, maximumByteCount: 13)
    }
    await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
      try await residency.acquire(handle, expectedDataIdentity: other.identity,
        expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    }
    let token = try await residency.acquire(handle, expectedDataIdentity: source.identity,
      expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    #expect(try await copiedBytes(residency, token) == [0, 0, 0, 0, 0, 0, 72, 66, 0, 0, 200, 66, 7])
    try await residency.release(token)
    _ = try await residency.clear(handle)
    let replacement = try await residency.publishScalarOverlayData(overlays, maximumByteCount: 13)
    #expect(replacement != handle)
    await #expect(throws: MetalContractError.residentVolumeEvicted) {
      try await residency.acquire(handle, expectedDataIdentity: source.identity,
        expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    }
    let finalToken = try await residency.acquire(replacement, expectedDataIdentity: source.identity,
      expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    let closing = Task { try await residency.close() }
    for _ in 0..<10_000 {
      if await residency.snapshot().state == .closed { break }
      await Task.yield()
    }
    #expect(await residency.snapshot().state == .closed)
    #expect(await residency.snapshot().activeUseCount == 1)
    // An already admitted borrower can finish while close rejects new work.
    #expect(try await copiedBytes(residency, finalToken).last == 7)
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await residency.publishScalarOverlayData(overlays, maximumByteCount: 13)
    }
    try await residency.release(finalToken)
    _ = try await closing.value
    let final = await residency.snapshot()
    #expect(final.residentScalarOverlayDataCount == 0 && final.activeUseCount == 0)
    #expect(final.livePhysicalAllocationCount == 0 && !final.physicalAllocationAccountingViolation)
    #expect(final.lifetimePhysicalAllocationCount == 2 && final.lifetimePhysicalReleaseCount == 2)
    let resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0 && resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
  }

  private func copiedBytes(_ residency: MetalVolumeResidency,
    _ token: MetalResidentScalarOverlayDataUseToken) async throws -> [UInt8] {
    let lease = try await residency.borrow(token)
    let pointer = unsafe lease.buffer.buffer.contents().bindMemory(to: UInt8.self, capacity: 13)
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: 13))
  }

  @Test("canonical upload deduplicates data, excludes style and retains assessment independently")
  func canonicalOverlayData() throws {
    let red = try layer(bits: 7, blue: false, depth: 0)
    let blue = try layer(bits: 7, blue: true, depth: 2)
    let partial = try layer(bits: 3, blue: false, depth: 0)
    let single = try MetalScalarOverlaySource(stack([red]), maximumByteCount: 13)
    let duplicate = try MetalScalarOverlaySource(stack([red, blue]), maximumByteCount: 13)
    #expect(single.identity == duplicate.identity)
    #expect(duplicate.entries.count == 1 && duplicate.layerEntryIndices == [0, 0])
    #expect(duplicate.byteCount == 13)
    let forward = try MetalScalarOverlaySource(stack([red, partial]), maximumByteCount: 26)
    let reverse = try MetalScalarOverlaySource(stack([partial, blue]), maximumByteCount: 26)
    #expect(forward.identity == reverse.identity && forward.identity != single.identity)
    #expect(forward.layerEntryIndices == Array(reverse.layerEntryIndices.reversed()))
    #expect(throws: MetalContractError.resourceSizeOverflow) {
      try MetalScalarOverlaySource(stack([red]), maximumByteCount: 12)
    }
    try forward.validateValues()
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 26, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    try unsafe forward.fill(buffer)
    for entry in forward.entries {
      let values = unsafe buffer.contents().advanced(by: entry.scalarByteOffset)
        .bindMemory(to: Float.self, capacity: 3)
      for (index, expected) in [Float(0), 50, 100].enumerated() { #expect(unsafe values[index] == expected) }
      let mask = unsafe buffer.contents().advanced(by: entry.assessmentByteOffset)
        .bindMemory(to: UInt8.self, capacity: 1)
      let expectedMask = try #require(entry.assessment).storage.byte(at: 0)
      #expect(unsafe mask[0] == expectedMask)
    }
  }

  @Test("combined upload refuses a short target without writes and responds to cancellation")
  func uploadRefusals() async throws {
    let layers = try stack([layer(bits: 3, blue: false, depth: 0)])
    let source = try MetalScalarOverlaySource(layers, maximumByteCount: 13)
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 12, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    unsafe buffer.contents().initializeMemory(as: UInt8.self, repeating: 0xA5, count: 12)
    #expect(throws: MetalContractError.resourceAllocationFailed) { try unsafe source.fill(buffer) }
    let bytes = unsafe buffer.contents().bindMemory(to: UInt8.self, capacity: 12)
    for index in 0..<12 { #expect(unsafe bytes[index] == 0xA5) }
    let cancelled = Task {
      unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
      #expect(throws: CancellationError.self) { try source.validateValues() }
      #expect(throws: CancellationError.self) {
        try MetalScalarOverlaySource(layers, maximumByteCount: 13)
      }
    }
    await cancelled.value
  }

  private func stack(_ layers: [RenderScalarPlaneOverlays.Layer]) throws -> RenderScalarPlaneOverlays {
    try .init(layers: layers, maximumLayers: 3, maximumRetainedBytes: 12)
  }

  private func layer(bits: UInt8, blue: Bool, depth: Double) throws -> RenderScalarPlaneOverlays.Layer {
    let volume = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [0, 50, 100])
    let mask = try BinaryVoxelMask(packedBits: .init(copying: [bits], budget: .init(maximumBytes: 1)),
      geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
    return try .init(overlay: .init(volume: volume, component: 0, assessment: mask,
      mapping: .init(centre: blue ? 25 : 50, width: 100, function: .linearExact),
      color: .init(red: blue ? 0 : 1, green: 0, blue: blue ? 1 : 0, opacity: 1),
      maximumRetainedBytes: 4), depthOffset: depth)
  }

  @Test("offset upload preserves guard bytes and matches the original source conversion")
  func offsetUpload() throws {
    let source = try source()
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 20, options: .storageModeShared),
      let original = device.makeBuffer(length: 12, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    unsafe buffer.contents().initializeMemory(as: UInt8.self, repeating: 0xA5, count: 20)
    try unsafe source.fill(buffer, byteOffset: 4)
    try unsafe source.fill(original)
    let bytes = unsafe buffer.contents().bindMemory(to: UInt8.self, capacity: 20)
    for index in [0, 1, 2, 3, 16, 17, 18, 19] { #expect(unsafe bytes[index] == 0xA5) }
    let values = unsafe buffer.contents().advanced(by: 4).bindMemory(to: Float.self, capacity: 3)
    let baseline = unsafe original.contents().bindMemory(to: Float.self, capacity: 3)
    for (index, expected) in [Float(0), 50, 100].enumerated() {
      #expect(unsafe values[index] == expected)
      #expect(unsafe values[index].bitPattern == baseline[index].bitPattern)
    }
  }

  @Test("negative, misaligned, oversized and overflowed regions refuse before writing")
  func invalidRegions() throws {
    let source = try source()
    guard let device = MTLCreateSystemDefaultDevice(),
      let buffer = device.makeBuffer(length: 20, options: .storageModeShared)
    else { throw MetalContractError.deviceUnavailable }
    unsafe buffer.contents().initializeMemory(as: UInt8.self, repeating: 0xA5, count: 20)
    for offset in [-4, 1, 12, Int.max - 3] {
      #expect(throws: MetalContractError.resourceAllocationFailed) {
        try unsafe source.fill(buffer, byteOffset: offset)
      }
    }
    let bytes = unsafe buffer.contents().bindMemory(to: UInt8.self, capacity: 20)
    for index in 0..<20 { #expect(unsafe bytes[index] == 0xA5) }
  }

  private func source() throws -> MetalScalarFieldSource {
    try .init(field: .init(sourceVolume: PH03Fixture.volume(dimensions: (3, 1, 1),
      values: [0, 50, 100])), component: 0, values: .stored)
  }
}
