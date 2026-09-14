// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@testable import VoxeliaImaging
@testable import VoxeliaMetal

@Suite("Native 32-bit scalar contracts", .serialized)
struct NativeScalar32Tests {
  @Test("literal full-width and shifted words decode exactly in both byte orders")
  func exactStoredWords() throws {
    let cases: [(NativeScalarEncoding, Int, Int, [UInt8], [Int64])] = [
      (
        .signedInteger32, 32, 31,
        [0, 0, 0, 128, 255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 127],
        [-2_147_483_648, -1, 0, 2_147_483_647]
      ),
      (
        .unsignedInteger32, 32, 31,
        [0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 1, 255, 255, 255, 255],
        [0, 65_536, 16_777_217, 4_294_967_295]
      ),
      (
        .signedInteger32, 24, 30,
        [127, 0, 0, 128, 255, 255, 255, 255, 127, 0, 0, 192, 255, 255, 255, 191],
        [0, -1, -8_388_608, 8_388_607]
      ),
    ]
    for (encoding, bits, high, littleBytes, expected) in cases {
      for order in VoxelByteOrder.allCases {
        let bytes =
          order == .littleEndian
          ? littleBytes
          : stride(from: 0, to: littleBytes.count, by: 4)
            .flatMap { Array(littleBytes[$0..<($0 + 4)].reversed()) }
        let volume = try make(
          expected, encoding: encoding, order: order,
          bits: bits, high: high, literalBytes: bytes)
        #expect(try stored(volume) == expected)
        #expect(try (0..<bytes.count).map { try volume.storage.byte(at: $0) } == bytes)
        #expect(volume.layout.byteCount == 16 && volume.layout.xStrideBytes == 4)
      }
    }
    #expect(
      throws: ImagingContractError.invalidSignificantBits(
        bitsStored: 64, highBit: 63, allocatedBits: 64)
    ) {
      try SignificantBitLayout(bitsStored: 64, highBit: 63, allocatedBits: 64)
    }
  }

  @Test("source sampling preserves distinctions beyond Float's exact integer range")
  func sourcePrecisionAndExclusion() throws {
    let volume = try make(
      [16_777_217, 16_777_218], calibration: LinearCalibration(slope: -2, intercept: 100))
    let sampler = try ScalarVolumeSampler(volume: volume)
    let point = try FinitePoint3D(x: 0.5, y: 0, z: 0)
    #expect(
      try sampler.sample(atWorldPoint: point, interpolation: .linear, values: .stored)?.value
        == 16_777_217.5)
    #expect(
      try sampler.sample(atWorldPoint: point, interpolation: .linear, values: .calibrated)?.value
        == -33_554_335)
    let excluded = try make(
      [4_294_967_295, 16_777_217],
      exclusion: ScalarStoredValueExclusion(
        inclusiveLowerBound: 4_294_967_295, upperBound: 4_294_967_295))
    let exclusionSampler = try ScalarVolumeSampler(volume: excluded)
    #expect(
      try exclusionSampler.sample(
        atWorldPoint: .init(x: 0, y: 0, z: 0),
        interpolation: .nearest, values: .stored) == nil)
    #expect(
      try exclusionSampler.sample(
        atWorldPoint: point, interpolation: .linear,
        values: .stored)?.value == 16_777_217)
  }

  @Test("fractional and integer reduction retain wide values, signed rounding and endian layout")
  func reductions() throws {
    for order in VoxelByteOrder.allCases {
      for (encoding, start) in [
        (NativeScalarEncoding.unsignedInteger32, Int64(4_000_000_000)),
        (.signedInteger32, Int64(-2_000_000_000)),
      ] {
        let source = try make((0..<5).map { start + Int64($0) }, encoding: encoding, order: order)
        let area = try ScalarVolumeAreaReduction.reduce(
          source, along: .x, to: 3, maximumByteCount: 12)
        #expect(try stored(area) == [start, start + 2, start + 4])
        #expect(
          area.byteOrder == source.byteOrder && area.significantBits == source.significantBits)
        let block = try make((0..<4).map { start + Int64($0) }, encoding: encoding, order: order)
        let box = try ScalarVolumeBoxReduction.reduce(
          block,
          by: ScalarVolumeReductionFactors(x: 2, y: 1, z: 1), maximumByteCount: 8)
        let expected = encoding.isSigned ? [start, start + 2] : [start + 1, start + 3]
        #expect(try stored(box) == expected)
      }
    }
  }

  @Test("sentinel adoption and support codec preserve values outside 16-bit containers")
  func wideSupportStorage() throws {
    let source = try make([16_777_217, 16_777_218], order: .bigEndian)
    let adoption = try ScalarVolumeExclusionSentinel.adopt(source, maximumVoxelCount: 2)
    #expect(adoption.adoptedStoredValue == 16_777_216)
    #expect(adoption.volume.storage == source.storage)
    #expect(try stored(adoption.volume) == [16_777_217, 16_777_218])
    let codec = StoredValueCodec(source)
    var bytes = [UInt8](repeating: 0, count: 8)
    unsafe bytes.withUnsafeMutableBufferPointer { pointer in
      unsafe codec.encode(4_294_967_295, into: pointer, at: 0)
      unsafe codec.encode(16_777_217, into: pointer, at: 4)
    }
    #expect(bytes == [255, 255, 255, 255, 1, 0, 0, 1])
    let decoded = unsafe bytes.withUnsafeBufferPointer { pointer in
      unsafe [codec.decode(pointer, at: 0), codec.decode(pointer, at: 4)]
    }
    #expect(decoded == [4_294_967_295, 16_777_217])
  }

  @Test("the largest admitted box preserves signed and unsigned full-width extremes")
  func maximumBoxAccumulation() throws {
    for (encoding, value) in [
      (NativeScalarEncoding.unsignedInteger32, Int64(4_294_967_295)),
      (.signedInteger32, Int64(-2_147_483_648)),
    ] {
      let source = try make(
        [Int64](repeating: value, count: 512), encoding: encoding,
        dimensions: (8, 8, 8))
      let output = try ScalarVolumeBoxReduction.reduce(
        source,
        by: ScalarVolumeReductionFactors(x: 8, y: 8, z: 8), maximumByteCount: 4)
      #expect(try stored(output) == [value])
    }
  }

  @Test("component exclusion writes wide sentinels while retaining calibrated structure exactly")
  func wideComponentExclusion() throws {
    let base: Int64 = 16_777_217
    let size = (16, 12, 10)
    func index(_ x: Int, _ y: Int, _ z: Int) -> Int { x + 16 * y + 192 * z }
    var values = [Int64](repeating: base + 10, count: 1920)
    for z in 0..<10 {
      for y in 2...8 { for x in 2...9 { values[index(x, y, z)] = base + 120 } }
      for y in 4...6 { for x in 4...7 { values[index(x, y, z)] = base + 240 } }
      for y in 10...11 { for x in 1...7 { values[index(x, y, z)] = base + 150 } }
    }
    for order in VoxelByteOrder.allCases {
      let source = try make(
        values, order: order, dimensions: size,
        calibration: LinearCalibration(slope: 1, intercept: -Double(base)),
        exclusion: ScalarStoredValueExclusion(inclusiveLowerBound: base, upperBound: base))
      let result = try ScalarVolumeSupportExclusion.exclude(
        source,
        policy: ScalarVolumeSupportExclusionPolicy(
          calibratedThreshold: 100,
          calibratedDenseThreshold: 200, minimumDenseVoxelCount: 20,
          minimumBoundaryFaces: 2, maximumExcludedFraction: 0.3), maximumVoxelCount: 1920)
      guard case .applied(let output, let report) = result else {
        Issue.record("Expected bounded component exclusion")
        return
      }
      #expect(report.excludedVoxelCount == 140 && report.componentCount == 2)
      for z in 0..<10 {
        for y in 0..<12 {
          for x in 0..<16 {
            let excluded = (1...7).contains(x) && (10...11).contains(y)
            #expect(
              try output.storedInteger(x: x, y: y, z: z)
                == (excluded ? base : values[index(x, y, z)]))
          }
        }
      }
      #expect(output.geometry == source.geometry && output.calibration == source.calibration)
      #expect(output.byteOrder == order)
    }
  }

  @Test("wide Float conversion refuses inexact values, with a stable refusal identity")
  func conversionBoundary() throws {
    for value in [0.0, -2_147_483_648, 16_777_216, 16_777_218, 4_294_967_296] {
      try MetalWideScalarConversion.requireExact(value, converted: Float(value))
    }
    for value in [16_777_217.0, -16_777_217, 4_294_967_295, 0.1] {
      #expect(throws: MetalContractError.deviceScalarConversionInexact) {
        try MetalWideScalarConversion.requireExact(value, converted: Float(value))
      }
    }
    #expect(
      MetalRefusalRegistry.identity(for: .deviceScalarConversionInexact).code == "VOX-MTL-042")
  }

  @Test(
    "resident and nonresident paths refuse inexact wide ingress before any resource reservation")
  func actualMetalIngress() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger(1)
    let residency = await executor.makeVolumeResidency(
      identity: try MetalVolumeResidencyIdentity(opaqueIdentity: identity(2)), ledger: ledger)
    let inexact = try make([Int64](repeating: 16_777_217, count: 8), dimensions: (2, 2, 2))
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) {
      try await residency.publish(inexact)
    }
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) {
      try await executor.execute(
        request: request(inexact), ledger: ledger,
        reservationIdentity: ResourceReservationIdentity(opaqueIdentity: identity(3)))
    }
    #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    #expect(await residency.snapshot().lifetimePhysicalAllocationCount == 0)
    let exact = try make([Int64](repeating: 16_777_216, count: 8), dimensions: (2, 2, 2))
    _ = try await residency.publish(exact)
    #expect(await residency.snapshot().residentVolumeCount == 1)
    _ = try await residency.close()
    #expect(await ledger.snapshot().activeReservationCount == 0)
    #expect(await residency.snapshot().livePhysicalAllocationCount == 0)
  }

  @Test("exactly represented 16-bit and 32-bit fields produce identical actual Metal readback")
  func actualMetalRepresentationParity() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger(4)
    let values: [Int64] = [1, 32, 64, 96, 128, 160, 192, 255]
    let wide = try make(values, dimensions: (2, 2, 2))
    let narrow = try make(values, encoding: .unsignedInteger16, dimensions: (2, 2, 2))
    let a = try await executor.execute(
      request: request(wide), ledger: ledger,
      reservationIdentity: ResourceReservationIdentity(opaqueIdentity: identity(5)))
    let b = try await executor.execute(
      request: request(narrow), ledger: ledger,
      reservationIdentity: ResourceReservationIdentity(opaqueIdentity: identity(6)))
    guard case .offscreenReadback(let widePixels) = a.result.output,
      case .offscreenReadback(let narrowPixels) = b.result.output
    else {
      Issue.record("Expected explicit offscreen readback")
      return
    }
    #expect(widePixels.storage == narrowPixels.storage)
    #expect(await ledger.snapshot().activeReservationCount == 0)
  }

  private func make(
    _ values: [Int64], encoding: NativeScalarEncoding = .unsignedInteger32,
    order: VoxelByteOrder = .littleEndian, bits: Int? = nil, high: Int? = nil,
    literalBytes: [UInt8]? = nil, dimensions: (Int, Int, Int)? = nil,
    calibration: LinearCalibration = .identity,
    exclusion: ScalarStoredValueExclusion = .none
  ) throws -> NativeScalarVolume {
    let size = dimensions ?? (values.count, 1, 1)
    let bitCount = bits ?? encoding.allocatedBits
    let highBit = high ?? encoding.allocatedBits - 1
    let bytes =
      literalBytes
      ?? values.flatMap { value in
        let word =
          (UInt64(bitPattern: value) & ((UInt64(1) << bitCount) - 1)) << (highBit + 1 - bitCount)
        return (0..<encoding.bytesPerComponent).map { index in
          let shift = (order == .littleEndian ? index : encoding.bytesPerComponent - 1 - index) * 8
          return UInt8(truncatingIfNeeded: word >> shift)
        }
      }
    let base = try PH03Fixture.volume(
      dimensions: size, values: [UInt8](repeating: 0, count: values.count))
    return try NativeScalarVolume(
      storage: ImmutableByteStorage(
        copying: bytes, budget: ByteStorageBudget(maximumBytes: bytes.count)),
      layout: ContiguousVolumeLayout(
        dimensions: base.layout.dimensions, encoding: encoding, components: [.scalar]),
      byteOrder: order,
      significantBits: SignificantBitLayout(
        bitsStored: bitCount, highBit: highBit,
        allocatedBits: encoding.allocatedBits), calibration: calibration, polarity: .lowValuesDark,
      geometry: base.geometry, sourceIdentity: identity(7), storedValueExclusion: exclusion)
  }

  private func stored(_ volume: NativeScalarVolume) throws -> [Int64] {
    try (0..<volume.layout.dimensions.x).map { try volume.storedInteger(x: $0, y: 0, z: 0) }
  }

  private func identity(_ value: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain("voxelia.tests.native32.v1"), canonicalPayload: [value])
  }

  private func ledger(_ value: UInt8) throws -> BoundedResourceLedger {
    BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity: identity(value)),
      budget: try ResourceBudget(
        maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
  }

  private func request(_ volume: NativeScalarVolume) throws -> RenderRequest {
    try RenderRequest(
      scene: RenderScene(
        volume: volume,
        camera: ParallelRenderCamera(
          nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
          columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
          viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2),
        transferFunction: RenderTransferFunction(controlPoints: [
          .init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
          .init(scalar: 255, value: .init(red: 1, green: 0.5, blue: 0.25, opacity: 1)),
        ]), background: .init(red: 0, green: 0, blue: 0, opacity: 0)),
      viewport: .init(columns: 2, rows: 2),
      quality: .init(
        sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 4,
        maximumSamplesPerRay: 4, maximumTotalSamples: 16),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
  }
}
