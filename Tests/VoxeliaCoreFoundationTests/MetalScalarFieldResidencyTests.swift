// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage

@testable import VoxeliaMetal

@Suite("Retained scalar fields in the shared Metal resource owner")
struct MetalScalarFieldResidencyTests {
  @Test(
    "source preflight predicts publication, stored/calibrated views reuse it, and frames do not re-upload"
  )
  func retainedViewReuse() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let base = try PH03Fixture.volume(
      dimensions: (2, 2, 2), values: [0, 32, 64, 96, 128, 160, 192, 224])
    let volume = try NativeScalarVolume(
      storage: base.storage, layout: base.layout, byteOrder: base.byteOrder,
      significantBits: base.significantBits, calibration: .init(slope: -0.5, intercept: 128),
      polarity: .lowValuesDark, geometry: base.geometry, sourceIdentity: base.sourceIdentity)
    let field = try ScalarImageField(sourceVolume: volume)
    let preflight = try await residency.preflightScalarFieldFloat32(field, values: .stored)
    #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    #expect(await residency.snapshot().lifetimePhysicalAllocationCount == 0)
    let handle = try await residency.publishScalarFieldFloat32(field, values: .stored)
    #expect(try await residency.publishScalarFieldFloat32(field, values: .calibrated) == handle)
    let publication = await residency.snapshot()
    #expect(publication.residentVolumeCount == 0)
    #expect(publication.residentScalarFieldCount == 1)
    #expect(publication.accountedResidentBytes == preflight.accountedBytes)
    #expect(publication.requestedResidentBytes == preflight.requestedBytes)
    for index in 0..<100 {
      let request = try request(
        field, x: Double(index % 3) * 0.25,
        z: Double(index % 5) * 0.25, values: index % 2 == 0 ? .stored : .calibrated,
        centre: index % 2 == 0 ? 127.5 : 90)
      let transient = try await executor.executeScalarPlaneFloat32(
        request: request, maximumSampleCount: 4,
        ledger: ledger, reservationIdentity: reservation(1))
      let retained = try await executor.executeScalarPlaneFloat32(
        request: request, residentField: handle,
        residency: residency, maximumSampleCount: 4, ledger: ledger,
        reservationIdentity: reservation(2))
      #expect(retained.result == transient.result)
      #expect(retained.residentField == handle)
      #expect(transient.residentField == nil)
      #expect(retained.residentSourceAllocatedBytes == publication.actualResidentBytes)
      #expect(
        retained.actualAllocatedBytes + retained.residentSourceAllocatedBytes
          == transient.actualAllocatedBytes)
      #expect(
        retained.accountedResourceBytes + preflight.accountedBytes
          == transient.accountedResourceBytes)
    }
    let rendered = await residency.snapshot()
    #expect(rendered.activeUseCount == 0)
    #expect(rendered.lifetimePublicationCount == 1)
    #expect(rendered.lifetimePhysicalAllocationCount == 1)
    #expect(rendered.lifetimeReuseCount == 100)
    _ = try await residency.close()
    try await expectDrained(residency, ledger, publications: 1)
  }

  @Test("signed 16-bit shifted big-endian source retains exact corner values and exclusions")
  func native16Field() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let values: [Int16] = [-2048, -1024, 0, 1, 1023, 2047]
    let bytes = values.flatMap { value -> [UInt8] in
      let shifted = (UInt16(bitPattern: value) & 0x0fff) << 3
      return [UInt8(truncatingIfNeeded: shifted >> 8), UInt8(truncatingIfNeeded: shifted)]
    }
    let base = try PH03Fixture.volume(dimensions: (3, 2, 1), values: [0, 0, 0, 0, 0, 0])
    let volume = try NativeScalarVolume(
      storage: .init(copying: bytes, budget: .init(maximumBytes: bytes.count)),
      layout: .init(
        dimensions: base.layout.dimensions, encoding: .signedInteger16, components: [.scalar]),
      byteOrder: .bigEndian, significantBits: .init(bitsStored: 12, highBit: 14, allocatedBits: 16),
      calibration: .identity, polarity: .lowValuesDark, geometry: base.geometry,
      sourceIdentity: identity(9),
      storedValueExclusion: .init(inclusiveLowerBound: -2048, upperBound: -2048))
    let field = try ScalarImageField(sourceVolume: volume)
    let handle = try await residency.publishScalarFieldFloat32(field, values: .stored)
    let source = try MetalScalarFieldSource(field: field, component: 0, values: .stored)
    let token = try await residency.acquire(
      handle, expectedSourceIdentity: source.identity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    let actual = try await copied(residency, token, count: 6)
    #expect(actual[0].bitPattern == MetalScalarSampleEncoding.excludedBitPattern)
    #expect(Array(actual.dropFirst()) == [-1024, 0, 1, 1023, 2047])
    try await residency.release(token)
    #expect(volume.storage == field.volume.storage)
    #expect(try volume.storedInteger(x: 0, y: 0, z: 0) == -2048)
    _ = try await residency.close()
    try await expectDrained(residency, ledger, publications: 1)
  }

  @Test(
    "volume and original/transformed fields coexist; wrong-source binding refuses before frame reservation"
  )
  func sharedOwnerAndBindings() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 1, 2, 3, 4, 5, 6, 7])
    let volumeHandle = try await residency.publish(volume)
    let field = try ScalarImageField(sourceVolume: volume)
    let original = try await residency.publishScalarFieldFloat32(field, values: .stored)
    let domain = try ScalarValueDomainDescriptor(
      identity: .init(opaqueIdentity: identity(3)), unit: nil, provenance: nil)
    let pipeline = try ScalarValuePipeline(
      inputDomain: domain, outputDomain: domain,
      transform: .lookupTable(
        .init(
          inputOrigin: 0, inputStep: 1,
          values: [0, 1, 4, 9, 16, 25, 36, 49], interpolation: .nearest)))
    let transformed = try await residency.publishScalarFieldFloat32(
      field, values: .pipeline(pipeline))
    #expect(transformed != original)
    let state = await residency.snapshot()
    #expect(state.residentVolumeCount == 1)
    #expect(state.residentScalarFieldCount == 2)
    #expect(state.livePhysicalAllocationCount == 3)
    let ledgerBytes = await ledger.snapshot().residentBytes
    #expect(state.accountedResidentBytes == ledgerBytes)
    let wrong = try request(field, values: .pipeline(pipeline))
    let before = await ledger.snapshot().lifetimeReservationCount
    await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
      try await executor.executeScalarPlaneFloat32(
        request: wrong, residentField: original,
        residency: residency, maximumSampleCount: 4, ledger: ledger,
        reservationIdentity: reservation(4))
    }
    #expect(await ledger.snapshot().lifetimeReservationCount == before)
    _ = try await executor.executeScalarPlaneFloat32(
      request: wrong, residentField: transformed,
      residency: residency, maximumSampleCount: 4, ledger: ledger,
      reservationIdentity: reservation(4))
    _ = try await residency.clear(original)
    #expect(await residency.snapshot().livePhysicalAllocationCount == 2)
    let volumeUse = try await residency.acquire(
      volumeHandle, expectedVolumeIdentity: volume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    try await residency.release(volumeUse)
    let evicted = try await residency.evictAllForMemoryPressure()
    #expect(evicted.count == 2)
    await #expect(throws: MetalContractError.residentVolumeEvicted) {
      try await executor.executeScalarPlaneFloat32(
        request: wrong, residentField: transformed,
        residency: residency, maximumSampleCount: 4, ledger: ledger,
        reservationIdentity: reservation(4))
    }
    _ = try await residency.close()
    try await expectDrained(residency, ledger, publications: 3)
  }

  @Test("close waits for both typed leases and rejects new work while existing borrowers drain")
  func mixedCloseAndDrain() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [1, 2, 3, 4, 5, 6, 7, 8])
    let v = try await residency.publish(volume)
    let field = try ScalarImageField(sourceVolume: volume)
    let f = try await residency.publishScalarFieldFloat32(field, values: .stored)
    let vt = try await residency.acquire(
      v, expectedVolumeIdentity: volume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    let ft = try await residency.acquire(
      f,
      expectedSourceIdentity: MetalScalarFieldSource(field: field, component: 0, values: .stored)
        .identity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    let closing = Task { try await residency.close() }
    for _ in 0..<10_000 {
      if await residency.snapshot().state == .closed { break }
      await Task.yield()
    }
    #expect(await residency.snapshot().state == .closed)
    #expect(await residency.snapshot().activeUseCount == 2)
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await residency.publishScalarFieldFloat32(field, values: .stored)
    }
    // Existing leases remain valid while close is pending.
    #expect(try await copied(residency, ft, count: 8) == [1, 2, 3, 4, 5, 6, 7, 8])
    try await residency.release(ft)
    try await residency.release(vt)
    _ = try await closing.value
    _ = try await residency.close()
    try await expectDrained(residency, ledger, publications: 2)
  }

  @Test(
    "memory-pressure batch closes every captured admission and preserves receipts for out-of-order release"
  )
  func batchEviction() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    var tokens: [MetalResidentScalarFieldUseToken] = []
    var handles: [MetalResidentScalarFieldHandle] = []
    for value: UInt8 in [1, 2] {
      let field = try ScalarImageField(
        sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [value]))
      let handle = try await residency.publishScalarFieldFloat32(field, values: .stored)
      handles.append(handle)
      tokens.append(
        try await residency.acquire(
          handle,
          expectedSourceIdentity: MetalScalarFieldSource(
            field: field, component: 0, values: .stored
          ).identity,
          expectedDeviceRegistryID: executor.deviceRegistryID,
          expectedLedgerIdentity: ledger.ledgerIdentity))
    }
    let pressure = Task { try await residency.evictAllForMemoryPressure() }
    for _ in 0..<10_000 {
      if await residency.snapshot().lifetimeEvictionCount == 2 { break }
      await Task.yield()
    }
    #expect(await residency.snapshot().lifetimeEvictionCount == 2)
    for handle in handles {
      await #expect(throws: MetalContractError.residentVolumeEvicted) {
        try await residency.acquire(
          handle, expectedSourceIdentity: handle.sourceIdentity,
          expectedDeviceRegistryID: executor.deviceRegistryID,
          expectedLedgerIdentity: ledger.ledgerIdentity)
      }
    }
    let replacement = try ScalarImageField(
      sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [3]))
    await #expect(throws: MetalContractError.residentVolumeEvicted) {
      try await residency.publishScalarFieldFloat32(replacement, values: .stored)
    }
    // Drain the later digest first, so batch bookkeeping must retain a receipt
    // after that entry disappears while the earlier digest is still in use.
    tokens.sort {
      $0.handle.sourceIdentity.bytes.lexicographicallyPrecedes($1.handle.sourceIdentity.bytes)
    }
    for token in tokens.reversed() { try await residency.release(token) }
    let receipts = try await pressure.value
    #expect(receipts.count == 2)
    #expect(receipts.allSatisfy { $0.reason == .memoryPressure })
    try await expectDrained(residency, ledger, publications: 2)
    _ = try await residency.close()
  }

  @Test(
    "retained-frame refusal unwinds borrowed buffers before source clear, including child-task Release execution"
  )
  func frameErrorUnwind() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let field = try ScalarImageField(
      sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [1]))
    let handle = try await residency.publishScalarFieldFloat32(field, values: .stored)
    let invalid = try ScalarDisplayPipeline(
      mapping: .transferFunction(
        .init(
          controlPoints: [
            .init(scalar: 16_777_216, output: 0), .init(scalar: 16_777_217, output: 1),
          ], outputRange: .normalized)))
    let bad = try request(field, mapping: invalid)
    let reservation = try reservation(6)
    let task = Task {
      try await executor.executeScalarPlaneFloat32(
        request: bad, residentField: handle,
        residency: residency, maximumSampleCount: 4, ledger: ledger,
        reservationIdentity: reservation)
    }
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) { try await task.value }
    #expect(await residency.snapshot().activeUseCount == 0)
    #expect(await ledger.snapshot().activeReservationCount == 1)
    _ = try await residency.clear(handle)
    try await expectDrained(residency, ledger, publications: 1)
    _ = try await residency.close()
  }

  @Test(
    "publication refuses inexact wide values without allocation and budget exhaustion leaves retained fields intact"
  )
  func admissionRefusals() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger(maximumBytes: 16 * 1024)
    let residency = await executor.makeVolumeResidency(identity: try residencyID(), ledger: ledger)
    let base = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let wide = try NativeScalarVolume(
      storage: .init(copying: [1, 0, 0, 1], budget: .init(maximumBytes: 4)),
      layout: .init(
        dimensions: base.layout.dimensions, encoding: .unsignedInteger32, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger32),
      calibration: .identity, polarity: .lowValuesDark, geometry: base.geometry,
      sourceIdentity: identity(9))
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) {
      try await residency.publishScalarFieldFloat32(.init(sourceVolume: wide), values: .stored)
    }
    #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    #expect(await residency.snapshot().lifetimePhysicalAllocationCount == 0)
    let field = try ScalarImageField(sourceVolume: base)
    let first = try await residency.publishScalarFieldFloat32(field, values: .stored)
    let second = try ScalarImageField(
      sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [2]))
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await residency.publishScalarFieldFloat32(second, values: .stored)
    }
    #expect(try await residency.publishScalarFieldFloat32(field, values: .stored) == first)
    #expect(await residency.snapshot().residentScalarFieldCount == 1)
    _ = try await residency.close()
    try await expectDrained(residency, ledger, publications: 1)
  }

  private func request(
    _ field: ScalarImageField, x: Double = 0, z: Double = 0,
    values: ScalarSamplingValues = .stored, centre: Double = 127.5,
    mapping: ScalarDisplayPipeline? = nil
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: .init(
        field: field,
        grid: .init(
          frame: .init(
            origin: .init(x: x, y: 0, z: z), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
          columns: 2, rows: 2, columnSpacing: 0.5, rowSpacing: 0.5),
        depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .linear,
        values: values, reduction: .mean),
      displayPipeline: mapping
        ?? .init(mapping: .window(.init(centre: centre, width: 255, function: .linearExact))),
      mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
  }

  private func identity(_ value: UInt8) throws -> VoxeliaOpaqueIdentity {
    .init(domain: try .init("voxelia.tests.scalar-field-residency.v1"), canonicalPayload: [value])
  }
  private func residencyID() throws -> MetalVolumeResidencyIdentity {
    try .init(opaqueIdentity: identity(1))
  }
  private func reservation(_ value: UInt8) throws -> ResourceReservationIdentity {
    try .init(opaqueIdentity: identity(value))
  }
  private func ledger(maximumBytes: UInt64 = 16 * 1024 * 1024) throws -> BoundedResourceLedger {
    .init(
      ledgerIdentity: try .init(opaqueIdentity: identity(2)),
      budget: try .init(maximumResidentBytes: maximumBytes, allocationGranularityBytes: 16 * 1024))
  }
  private func expectDrained(
    _ residency: MetalVolumeResidency, _ ledger: BoundedResourceLedger,
    publications: UInt64
  ) async throws {
    let snapshot = await residency.snapshot()
    #expect(snapshot.residentVolumeCount == 0)
    #expect(snapshot.residentScalarFieldCount == 0)
    #expect(snapshot.activeUseCount == 0)
    #expect(snapshot.livePhysicalAllocationCount == 0)
    #expect(snapshot.lifetimePublicationCount == publications)
    #expect(snapshot.lifetimePhysicalAllocationCount == publications)
    #expect(snapshot.lifetimePhysicalReleaseCount == publications)
    #expect(!snapshot.physicalAllocationAccountingViolation)
    let resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0)
    #expect(resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
  }
  private func copied(
    _ residency: MetalVolumeResidency, _ token: MetalResidentScalarFieldUseToken,
    count: Int
  ) async throws -> [Float] {
    let lease = try await residency.borrow(token)
    let pointer = unsafe lease.buffer.buffer.contents().bindMemory(to: Float.self, capacity: count)
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }
}
