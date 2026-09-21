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
    try unsafe fill(buffer, byteOffset: 0)
  }

  /// Fill a checked region of a shared immutable upload, without a staging copy.
  /// The original zero-offset entry point retains exactly the same conversion.
  @unsafe
  func fill(_ buffer: any MTLBuffer, byteOffset: Int) throws {
    let end = byteOffset.addingReportingOverflow(byteCount)
    guard byteOffset >= 0, byteOffset.isMultiple(of: MemoryLayout<Float>.alignment),
      !end.overflow, end.partialValue <= buffer.length
    else { throw MetalContractError.resourceAllocationFailed }
    let pointer = unsafe buffer.contents().advanced(by: byteOffset).bindMemory(
      to: Float.self, capacity: byteCount / MemoryLayout<Float>.stride)
    try forEachSample { index, value in unsafe pointer[index] = value }
  }

  private func forEachSample(_ body: (Int, Float) throws -> Void) throws {
    let volume = field.volume
    let layout = volume.layout
    let count = layout.voxelCount
    let bytesPerComponent = layout.componentStrideBytes
    let lowBit = UInt32(volume.significantBits.highBit + 1 - volume.significantBits.bitsStored)
    let bitsStored = volume.significantBits.bitsStored
    let mask = UInt32((UInt64(1) << UInt64(bitsStored)) - 1)
    let signBit = UInt32(1) << UInt32(bitsStored - 1)
    let signedRange = Int64(1) << Int64(bitsStored)
    let littleEndian = volume.byteOrder == .littleEndian
    // NativeScalarVolume proves exact storage length and contiguous strides;
    // init validates the component. Walking that immutable layout needs no
    // per-voxel XYZ arithmetic, allocation, or additional source buffer.
    try unsafe volume.storage.withUnsafeBytes { bytes in
      var offset = component * bytesPerComponent
      for index in 0..<count {
        if index & 255 == 0 { try Task.checkCancellation() }
        var raw: UInt32 = 0
        for byte in 0..<bytesPerComponent {
          let shift = littleEndian ? byte * 8 : (bytesPerComponent - 1 - byte) * 8
          raw |= unsafe UInt32(bytes[offset + byte]) << UInt32(shift)
        }
        let significant = (raw >> lowBit) & mask
        let stored = layout.encoding.isSigned && significant & signBit != 0
          ? Int64(significant) - signedRange : Int64(significant)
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
        // Do not advance past the last component of the final voxel.
        if index + 1 < count { offset += layout.xStrideBytes }
      }
    }
    try Task.checkCancellation()
  }
}
