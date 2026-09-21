// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// One immutable upload for raw scalar corners and independent assessment.
/// Canonical data order excludes display mapping, color, depth and layer order.
/// Conversion shares the existing scalar source; there is no normalized array.
struct MetalScalarOverlaySource: MetalResidentUploadSource {
  struct Entry: Sendable {
    let source: MetalScalarFieldSource
    let assessment: BinaryVoxelMask?
    let identity: VoxeliaDigest
    let scalarByteOffset: Int
    let assessmentByteOffset: Int
  }

  let entries: [Entry]
  let layerEntryIndices: [Int]
  let identity: VoxeliaDigest
  let byteCount: Int

  init(_ overlays: RenderScalarPlaneOverlays, maximumByteCount: Int) throws {
    try Task.checkCancellation()
    guard maximumByteCount >= 0 else { throw MetalContractError.resourceSizeOverflow }
    var unique: [VoxeliaDigest: (MetalScalarFieldSource, BinaryVoxelMask?)] = [:]
    var layerKeys: [VoxeliaDigest] = []
    var scalarBytes = 0, assessmentBytes = 0
    for layer in overlays.layers {
      try Task.checkCancellation()
      let source = try MetalScalarFieldSource(field: .init(sourceVolume: layer.overlay.volume),
        component: layer.overlay.component, values: .stored)
      let mask = layer.overlay.assessment
      var key = CanonicalDigestEncoder(domain: try .init("voxelia.metal.scalar-overlay-entry.v1"))
      key.append(source.identity)
      if let mask { key.append(mask.fieldIdentity) } else { key.append(UInt8(0)) }
      let digest = key.finalize()
      layerKeys.append(digest)
      if unique[digest] == nil {
        let nextScalar = scalarBytes.addingReportingOverflow(source.byteCount)
        let nextMask = assessmentBytes.addingReportingOverflow(mask?.storage.count ?? 0)
        let total = nextScalar.partialValue.addingReportingOverflow(nextMask.partialValue)
        guard !nextScalar.overflow, !nextMask.overflow, !total.overflow,
          total.partialValue <= maximumByteCount, UInt32(exactly: total.partialValue) != nil
        else { throw MetalContractError.resourceSizeOverflow }
        scalarBytes = nextScalar.partialValue
        assessmentBytes = nextMask.partialValue
        unique[digest] = (source, mask)
      }
    }
    // All Float regions precede the packed bytes, requiring no padding/staging.
    let keys = unique.keys.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
    var result: [Entry] = [], indexByKey: [VoxeliaDigest: Int] = [:]
    var scalarOffset = 0, maskOffset = scalarBytes
    var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.metal.scalar-overlay-data.v1"))
    encoder.append(UInt64(keys.count))
    for key in keys {
      try Task.checkCancellation()
      guard let (source, mask) = unique[key] else { throw MetalContractError.resourceAllocationFailed }
      indexByKey[key] = result.count
      result.append(.init(source: source, assessment: mask, identity: key,
        scalarByteOffset: scalarOffset, assessmentByteOffset: mask == nil ? Int(UInt32.max) : maskOffset))
      scalarOffset += source.byteCount
      maskOffset += mask?.storage.count ?? 0
      encoder.append(key)
    }
    layerEntryIndices = try layerKeys.map {
      try Task.checkCancellation()
      guard let index = indexByKey[$0] else { throw MetalContractError.resourceAllocationFailed }
      return index
    }
    entries = result
    byteCount = maskOffset
    identity = encoder.finalize()
  }

  func validateValues() throws {
    try Task.checkCancellation()
    for entry in entries { try entry.source.validateValues() }
  }

  @unsafe func fill(_ buffer: any MTLBuffer) throws {
    try Task.checkCancellation()
    guard buffer.length >= byteCount else { throw MetalContractError.resourceAllocationFailed }
    for entry in entries {
      try unsafe entry.source.fill(buffer, byteOffset: entry.scalarByteOffset)
      guard let assessment = entry.assessment else { continue }
      let pointer = unsafe buffer.contents().advanced(by: entry.assessmentByteOffset)
        .bindMemory(to: UInt8.self, capacity: assessment.storage.count)
      for index in 0..<assessment.storage.count {
        if index.isMultiple(of: 4096) { try Task.checkCancellation() }
        unsafe pointer[index] = try assessment.storage.byte(at: index)
      }
    }
    try Task.checkCancellation()
  }
}
