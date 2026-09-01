// SPDX-License-Identifier: MIT

import Dispatch
@unsafe @preconcurrency import Metal
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@testable import VoxeliaMetal

@Suite("D83 Metal volume residency optimization", .serialized)
struct D83MetalVolumeResidencyOptimizationTests {
  private struct EncodingFixture {
    let encoding: NativeScalarEncoding
    let byteOrder: VoxelByteOrder
    let significantBits: SignificantBitLayout
    let rawValues: [UInt16]
    let storedValues: [Int64]
  }

  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func ledger(
    _ byte: UInt8,
    maximumBytes: UInt64 = 16 * 1_024 * 1_024,
    granularity: UInt64 = 16 * 1_024
  ) throws -> BoundedResourceLedger {
    BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.d83.residency-ledger.v1", byte)
      ),
      budget: try ResourceBudget(
        maximumResidentBytes: maximumBytes,
        allocationGranularityBytes: granularity
      )
    )
  }

  private func residencyIdentity(_ byte: UInt8) throws -> MetalVolumeResidencyIdentity {
    try MetalVolumeResidencyIdentity(
      opaqueIdentity: opaque("voxelia.tests.d83.residency.v1", byte)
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

  private func encodedVolume(
    _ fixture: EncodingFixture,
    calibration: LinearCalibration,
    storedValueExclusion: ScalarStoredValueExclusion = .none
  ) throws -> NativeScalarVolume {
    let dimensions = try VolumeDimensions(x: 2, y: 2, z: 2)
    let layout = try ContiguousVolumeLayout(
      dimensions: dimensions,
      encoding: fixture.encoding,
      components: [.scalar, VolumeComponentMetadata(interpretation: .label)]
    )
    var bytes = [UInt8]()
    bytes.reserveCapacity(layout.byteCount)
    for raw in fixture.rawValues {
      append(raw, encoding: fixture.encoding, byteOrder: fixture.byteOrder, to: &bytes)
      append(
        fixture.encoding.bytesPerComponent == 1 ? 0x5A : 0xA55A,
        encoding: fixture.encoding,
        byteOrder: fixture.byteOrder,
        to: &bytes
      )
    }
    return try NativeScalarVolume(
      storage: ImmutableByteStorage(
        copying: bytes,
        budget: ByteStorageBudget(maximumBytes: bytes.count)
      ),
      layout: layout,
      byteOrder: fixture.byteOrder,
      significantBits: fixture.significantBits,
      calibration: calibration,
      polarity: .lowValuesDark,
      geometry: VoxelCenterGeometry(
        dimensions: dimensions,
        origin: FinitePoint3D(x: 0, y: 0, z: 0),
        xDirection: UnitVector3D(x: 1, y: 0, z: 0),
        yDirection: UnitVector3D(x: 0, y: 1, z: 0),
        zDirection: UnitVector3D(x: 0, y: 0, z: 1),
        spacing: VoxelSpacing3D(x: 1, y: 1, z: 1),
        requiring: .rightHanded
      ),
      sourceIdentity: opaque("voxelia.tests.d83.resident-encoding.v1", bytes[0]),
      storedValueExclusion: storedValueExclusion
    )
  }

  @Test("resident publication encodes exclusion before calibration in one allocation")
  func exactStoredValueExclusionPublication() async throws {
    let fixture = EncodingFixture(
      encoding: .signedInteger16,
      byteOrder: .littleEndian,
      significantBits: .fullWidth(for: .signedInteger16),
      rawValues: [0x8000, 0, 0x8000, 0, 0x8000, 0, 0x8000, 0],
      storedValues: [-32_768, 0, -32_768, 0, -32_768, 0, -32_768, 0]
    )
    let source = try encodedVolume(
      fixture,
      calibration: LinearCalibration(
        slope: Double.greatestFiniteMagnitude,
        intercept: 0
      ),
      storedValueExclusion: ScalarStoredValueExclusion(
        inclusiveLowerBound: -32_768,
        upperBound: -32_768
      )
    )
    let resourceLedger = try ledger(29)
    let executor = try MetalVolumeExecutor()
    let residency = await executor.makeVolumeResidency(
      identity: try residencyIdentity(29),
      ledger: resourceLedger
    )

    _ = try await residency.preflight(source)
    #expect((await residency.snapshot()).livePhysicalAllocationCount == 0)
    let handle = try await residency.publish(source)
    let token = try await residency.acquire(
      handle,
      expectedVolumeIdentity: source.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: resourceLedger.ledgerIdentity
    )
    let samples = try await unsafe copiedSamples(
      from: residency,
      useToken: token,
      count: fixture.storedValues.count
    )
    #expect(samples.enumerated().allSatisfy { index, sample in
      index.isMultiple(of: 2)
        ? sample.bitPattern == MetalScalarSampleEncoding.excludedBitPattern
        : sample.bitPattern == Float(0).bitPattern
    })
    try await residency.release(token)

    let published = await residency.snapshot()
    #expect(published.livePhysicalAllocationCount == 1)
    #expect(published.highWaterPhysicalAllocationCount == 1)
    #expect(published.lifetimePhysicalAllocationCount == 1)
    _ = try await residency.clear(handle)
    let cleared = await residency.snapshot()
    #expect(cleared.livePhysicalAllocationCount == 0)
    #expect(cleared.lifetimePhysicalReleaseCount == 1)
  }

  private func calibratedVolume(
    values: [UInt8],
    slope: Double,
    identityByte: UInt8
  ) throws -> NativeScalarVolume {
    let source = try PH03Fixture.volume(dimensions: (2, 2, 2), values: values)
    return try NativeScalarVolume(
      storage: source.storage,
      layout: source.layout,
      byteOrder: source.byteOrder,
      significantBits: source.significantBits,
      calibration: LinearCalibration(slope: slope, intercept: 0),
      polarity: source.polarity,
      geometry: source.geometry,
      sourceIdentity: opaque("voxelia.tests.d83.calibrated-volume.v1", identityByte)
    )
  }

  private func append(
    _ raw: UInt16,
    encoding: NativeScalarEncoding,
    byteOrder: VoxelByteOrder,
    to bytes: inout [UInt8]
  ) {
    guard encoding.bytesPerComponent == 2 else {
      bytes.append(UInt8(truncatingIfNeeded: raw))
      return
    }
    switch byteOrder {
    case .littleEndian:
      bytes.append(UInt8(truncatingIfNeeded: raw))
      bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
    case .bigEndian:
      bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
      bytes.append(UInt8(truncatingIfNeeded: raw))
    }
  }

  @unsafe
  private func copiedSamples(
    from residency: MetalVolumeResidency,
    useToken: MetalResidentVolumeUseToken,
    count: Int
  ) async throws -> [Float] {
    let lease = try await residency.borrow(useToken)
    let pointer = unsafe lease.buffer.buffer.contents().bindMemory(
      to: Float.self,
      capacity: count
    )
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }

  @Test("publication writes every native encoding directly and exactly")
  func exactEncodingSpecializedPublication() async throws {
    let fixtures = [
      EncodingFixture(
        encoding: .unsignedInteger8,
        byteOrder: .littleEndian,
        significantBits: .fullWidth(for: .unsignedInteger8),
        rawValues: [0, 1, 127, 255, 42, 200, 3, 254],
        storedValues: [0, 1, 127, 255, 42, 200, 3, 254]
      ),
      EncodingFixture(
        encoding: .signedInteger8,
        byteOrder: .littleEndian,
        significantBits: try SignificantBitLayout(
          bitsStored: 6,
          highBit: 7,
          allocatedBits: 8
        ),
        rawValues: [0x03, 0x07, 0x7B, 0x83, 0xFF, 0x87, 0x43, 0xC3],
        storedValues: [0, 1, 30, -32, -1, -31, 16, -16]
      ),
      EncodingFixture(
        encoding: .unsignedInteger16,
        byteOrder: .littleEndian,
        significantBits: .fullWidth(for: .unsignedInteger16),
        rawValues: [0, 1, 32_767, 65_535, 42, 50_000, 256, 0xABCD],
        storedValues: [0, 1, 32_767, 65_535, 42, 50_000, 256, 0xABCD]
      ),
      EncodingFixture(
        encoding: .unsignedInteger16,
        byteOrder: .bigEndian,
        significantBits: try SignificantBitLayout(
          bitsStored: 12,
          highBit: 15,
          allocatedBits: 16
        ),
        rawValues: [0x000F, 0x001F, 0x7FFF, 0xFFFF, 0x02AF, 0xC80E, 0x100D, 0xABCC],
        storedValues: [0, 1, 2_047, 4_095, 42, 3_200, 256, 0xABC]
      ),
      EncodingFixture(
        encoding: .signedInteger16,
        byteOrder: .littleEndian,
        significantBits: .fullWidth(for: .signedInteger16),
        rawValues: [0, 1, 0x7FFF, 0x8000, 0xFFFF, 0x8001, 0x4000, 0xC000],
        storedValues: [0, 1, 32_767, -32_768, -1, -32_767, 16_384, -16_384]
      ),
      EncodingFixture(
        encoding: .signedInteger16,
        byteOrder: .bigEndian,
        significantBits: try SignificantBitLayout(
          bitsStored: 12,
          highBit: 15,
          allocatedBits: 16
        ),
        rawValues: [0x800A, 0xFFFA, 0x000A, 0x001A, 0x7FFA, 0xC18A, 0x3E8A, 0x02AA],
        storedValues: [-2_048, -1, 0, 1, 2_047, -1_000, 1_000, 42]
      ),
    ]
    let calibration = try LinearCalibration(slope: -1.25, intercept: 7.5)
    let executor = try MetalVolumeExecutor()

    for (index, fixture) in fixtures.enumerated() {
      let byte = UInt8(index + 20)
      let resourceLedger = try ledger(byte)
      let residency = await executor.makeVolumeResidency(
        identity: try residencyIdentity(byte),
        ledger: resourceLedger
      )
      let source = try encodedVolume(fixture, calibration: calibration)
      let expected = try fixture.storedValues.map {
        Float(try calibration.apply(to: $0))
      }
      if index.isMultiple(of: 2) {
        let preflight = try await residency.preflight(source)
        #expect(preflight.count == 1)
        #expect((await residency.snapshot()).livePhysicalAllocationCount == 0)
      }

      let handle = try await residency.publish(source)
      let token = try await residency.acquire(
        handle,
        expectedVolumeIdentity: source.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: resourceLedger.ledgerIdentity
      )
      let actual = try await unsafe copiedSamples(
        from: residency,
        useToken: token,
        count: expected.count
      )
      #expect(actual.map(\.bitPattern) == expected.map(\.bitPattern))
      try await residency.release(token)

      let published = await residency.snapshot()
      #expect(published.livePhysicalAllocationCount == 1)
      #expect(published.highWaterPhysicalAllocationCount == 1)
      #expect(published.lifetimePhysicalAllocationCount == 1)
      #expect(published.lifetimePublicationCount == 1)
      _ = try await residency.clear(handle)
      #expect((await residency.snapshot()).livePhysicalAllocationCount == 0)
    }
  }

  @Test("preflight cache is exact, side-effect free, and bound to content identity")
  func exactPreflightCache() async throws {
    let resourceLedger = try ledger(31)
    let executor = try MetalVolumeExecutor()
    let residency = await executor.makeVolumeResidency(
      identity: try residencyIdentity(31),
      ledger: resourceLedger
    )
    let extremeSlope = Double(Float.greatestFiniteMagnitude) * 2
    let safe = try calibratedVolume(
      values: Array(repeating: 0, count: 8),
      slope: extremeSlope,
      identityByte: 31
    )
    let unsafe = try calibratedVolume(
      values: [1, 0, 0, 0, 0, 0, 0, 0],
      slope: extremeSlope,
      identityByte: 32
    )
    let beforeResidency = await residency.snapshot()
    let beforeLedger = await resourceLedger.snapshot()

    let footprint = try await residency.preflight(safe)
    #expect(footprint.count == 1)
    #expect(await residency.snapshot() == beforeResidency)
    #expect(await resourceLedger.snapshot() == beforeLedger)
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await residency.preflight(unsafe)
    }
    #expect(await residency.snapshot() == beforeResidency)
    #expect(await resourceLedger.snapshot() == beforeLedger)

    let handle = try await residency.publish(safe)
    #expect((await residency.snapshot()).livePhysicalAllocationCount == 1)
    _ = try await residency.clear(handle)
    #expect((await residency.snapshot()).livePhysicalAllocationCount == 0)
  }

  #if DEBUG
    @Test("cancelled direct encoding releases its tracked physical allocation")
    func cancelledDirectEncodingBalancesPhysicalLifetime() async throws {
      guard let device = MTLCreateSystemDefaultDevice() else {
        Issue.record("A physical Metal device is required")
        return
      }
      let continueEncoding = DispatchSemaphore(value: 0)
      let allocationEvents = AsyncStream<Void>.makeStream()
      let resourceLedger = try ledger(30)
      let residency = MetalVolumeResidency(
        residencyIdentity: try residencyIdentity(30),
        ledger: resourceLedger,
        device: device,
        residentBufferDidAllocate: {
          allocationEvents.continuation.yield()
          _ = continueEncoding.wait(timeout: .now() + 5)
        }
      )
      let source = try volume(30)
      _ = try await residency.preflight(source)

      let publication = Task {
        try await residency.publish(source)
      }
      let observedAllocation = await withTaskGroup(of: Bool.self) { group in
        group.addTask {
          for await _ in allocationEvents.stream {
            return true
          }
          return false
        }
        group.addTask {
          try? await Task.sleep(for: .seconds(5))
          return false
        }
        let observed = await group.next() ?? false
        group.cancelAll()
        return observed
      }
      allocationEvents.continuation.finish()
      guard observedAllocation else {
        publication.cancel()
        continueEncoding.signal()
        _ = try? await publication.value
        Issue.record("Resident allocation was not observed")
        return
      }
      publication.cancel()
      continueEncoding.signal()
      await #expect(throws: CancellationError.self) {
        try await publication.value
      }

      let refused = await residency.snapshot()
      let released = await resourceLedger.snapshot()
      #expect(refused.state == .empty)
      #expect(refused.livePhysicalAllocationCount == 0)
      #expect(refused.highWaterPhysicalAllocationCount == 1)
      #expect(refused.lifetimePhysicalAllocationCount == 1)
      #expect(refused.lifetimePhysicalReleaseCount == 1)
      #expect(!refused.physicalAllocationAccountingViolation)
      #expect(refused.lifetimePublicationCount == 0)
      #expect(released.activeReservationCount == 0)
      #expect(released.residentBytes == 0)
      #expect(released.cumulativeReservedBytes == released.cumulativeReleasedBytes)
      _ = try await residency.close()
    }
  #endif
}
