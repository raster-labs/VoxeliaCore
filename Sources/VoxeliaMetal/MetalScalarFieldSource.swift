// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Source-buffer identity excludes the view grid and display mapping. Stored
/// and calibrated sampling share these stored corners: calibration is applied
/// after interpolation by the plane kernel. Explicit pipelines transform each
/// included corner and therefore have distinct buffer identities.
struct MetalScalarFieldSource: Sendable {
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
