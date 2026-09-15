// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import Foundation
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Contiguous scalar upload preparation", .serialized)
struct ScalarFieldLoadingPerformanceTests {
  @Test("encoding, endian, shifted bits, components and exclusions retain exact device bits")
  func exactTraversal() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    for encoding in [NativeScalarEncoding.unsignedInteger8, .signedInteger8,
                     .unsignedInteger16, .signedInteger16, .unsignedInteger32, .signedInteger32] {
      for byteOrder in [VoxelByteOrder.littleEndian, .bigEndian] {
        for components in 1...4 {
          let base = try PH03Fixture.volume(dimensions: (2, 3, 2), values: Array(repeating: 0, count: 12))
          let width = encoding.bytesPerComponent
          let bits = encoding.allocatedBits - 2
          let mask = (UInt64(1) << bits) - 1
          let expected: [Int64] = (0..<(12 * components)).map {
            encoding.isSigned ? Int64($0 % 4) - 2 : Int64($0 % 16)
          }
          var bytes: [UInt8] = []
          for value in expected {
            let packed = ((UInt64(bitPattern: value) & mask) << 1) | 1
            for byte in 0..<width {
              let shift = (byteOrder == .littleEndian ? byte : width - byte - 1) * 8
              bytes.append(UInt8(truncatingIfNeeded: packed >> shift))
            }
          }
          let volume = try NativeScalarVolume(
            storage: .init(copying: bytes, budget: .init(maximumBytes: bytes.count)),
            layout: .init(dimensions: base.layout.dimensions, encoding: encoding, componentCount: components),
            byteOrder: byteOrder,
            significantBits: .init(bitsStored: bits, highBit: bits, allocatedBits: encoding.allocatedBits),
            calibration: .init(slope: 2, intercept: -17), polarity: .lowValuesDark,
            geometry: base.geometry, sourceIdentity: base.sourceIdentity,
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
          let field = try ScalarImageField(sourceVolume: volume)
          for component in 0..<components {
            for values in [ScalarSamplingValues.stored, .calibrated] {
              let current = try MetalScalarFieldSource(field: field, component: component, values: values)
              let prior = try PreviousScalarFieldSource(field: field, component: component, values: values)
              #expect(current.identity == prior.identity && current.byteCount == prior.byteCount)
              try current.validateValues()
              let output = try #require(device.makeBuffer(length: current.byteCount, options: .storageModeShared))
              let reference = try #require(device.makeBuffer(length: prior.byteCount, options: .storageModeShared))
              try unsafe current.fill(output)
              try unsafe prior.fill(reference)
              let actual = unsafe output.contents().bindMemory(to: Float.self, capacity: 12)
              let old = unsafe reference.contents().bindMemory(to: Float.self, capacity: 12)
              for index in 0..<12 {
                let value = expected[index * components + component]
                let expectedBits = value == 0 ? MetalScalarSampleEncoding.excludedBitPattern : Float(value).bitPattern
                #expect(unsafe actual[index].bitPattern == expectedBits)
                #expect(unsafe actual[index].bitPattern == old[index].bitPattern)
              }
            }
          }
        }
      }
    }
  }

  @Test("large contiguous validation keeps cancellation and records comparable traversal timings")
  func boundedPreparation() async throws {
    let base = try PH03Fixture.volume(dimensions: (128, 128, 16), values: Array(repeating: 7, count: 262_144))
    let field = try ScalarImageField(sourceVolume: base)
    let current = try MetalScalarFieldSource(field: field, component: 0, values: .stored)
    let prior = try PreviousScalarFieldSource(field: field, component: 0, values: .stored)
    let clock = ContinuousClock()
    let start = clock.now
    try prior.validateValues()
    let middle = clock.now
    try current.validateValues()
    let end = clock.now
    print("SCALAR_PREPARATION_TIMING voxels=262144 previous=\(start.duration(to: middle)) current=\(middle.duration(to: end))")
    let cancelled = Task {
      unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
      try current.validateValues()
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
  }
}

private struct PreviousScalarFieldSource: Sendable {
  let field: ScalarImageField
  let component: Int
  let values: ScalarSamplingValues
  let identity: VoxeliaDigest
  let byteCount: Int

  init(field: ScalarImageField, component: Int, values: ScalarSamplingValues) throws {
    _ = try ScalarVolumeSampler(volume: field.volume, component: component)
    let d = field.volume.layout.dimensions
    guard [d.x, d.y, d.z].allSatisfy({ (1...8_388_608).contains($0) }) else {
      throw MetalContractError.unsupportedVolumeDimensions
    }
    let count = d.voxelCount
    let (bytes, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
    guard !overflow, bytes > 0, UInt32(exactly: count) != nil else {
      throw MetalContractError.resourceSizeOverflow
    }
    self.field = field
    self.component = component
    self.values = values
    byteCount = bytes
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.metal.scalar-field-float32-source.v1"))
    encoder.append(field.fieldIdentity)
    encoder.append(UInt64(component))
    if case .pipeline(let pipeline) = values {
      encoder.append(UInt8(1))
      encoder.append(pipeline.contentIdentity)
    } else {
      encoder.append(UInt8(0))
    }
    identity = encoder.finalize()
  }

  func validateValues() throws {
    try forEachSample { _, _ in }
  }

  @unsafe
  func fill(_ buffer: any MTLBuffer) throws {
    guard buffer.length >= byteCount else { throw MetalContractError.resourceAllocationFailed }
    let pointer = unsafe buffer.contents().bindMemory(
      to: Float.self, capacity: byteCount / MemoryLayout<Float>.stride)
    try forEachSample { index, value in unsafe pointer[index] = value }
  }

  private func forEachSample(_ body: (Int, Float) throws -> Void) throws {
    let volume = field.volume
    let d = volume.layout.dimensions
    var index = 0
    for z in 0..<d.z {
      for y in 0..<d.y {
        for x in 0..<d.x {
          if index & 255 == 0 { try Task.checkCancellation() }
          let stored = try volume.storedInteger(x: x, y: y, z: z, component: component)
          let value: Double?
          if volume.storedValueExclusion.excludes(stored) {
            value = nil
          } else if case .pipeline(let pipeline) = values {
            value = try pipeline.apply(toStoredValue: stored)
          } else {
            value = Double(stored)
          }
          let converted: Float
          if let value {
            converted = Float(value)
            guard converted.isFinite else {
              throw MetalContractError.deviceScalarConversionNotFinite
            }
            if volume.layout.encoding.bytesPerComponent == 4 {
              try MetalWideScalarConversion.requireExact(value, converted: converted)
            }
          } else {
            converted = MetalScalarSampleEncoding.excluded
          }
          try body(index, converted)
          index += 1
        }
      }
    }
    try Task.checkCancellation()
  }
}
