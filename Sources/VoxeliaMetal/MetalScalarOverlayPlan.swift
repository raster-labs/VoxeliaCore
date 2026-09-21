// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import VoxeliaImaging
import VoxeliaRendering

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Per-frame overlay geometry and appearance; immutable voxel data is separate.
/// Each layer has three uint4 controls and two float4 vectors. Coordinate words
/// use the existing exact-nearest layout, shared by assessment and scalar reads.
struct MetalScalarOverlayPlan {
  let source: MetalScalarOverlaySource
  let vectors: [SIMD4<Float>]
  let controls: [SIMD4<UInt32>]
  let coordinateWordCount: Int
  private let coordinates: [MetalPlaneNearestCoordinates]
  private let starts: [Int]

  init(_ overlays: RenderScalarPlaneOverlays, geometry: ScalarSamplingGeometry,
    maximumDataBytes: Int, maximumCoordinateBytes: Int) throws {
    try Task.checkCancellation()
    guard maximumCoordinateBytes >= 0 else { throw MetalContractError.resourceSizeOverflow }
    source = try MetalScalarOverlaySource(overlays, maximumByteCount: maximumDataBytes)
    var maps: [MetalPlaneNearestCoordinates] = [], offsets: [Int] = []
    var words = 0, rows: [SIMD4<Float>] = [], headers: [SIMD4<UInt32>] = []
    for (index, layer) in overlays.layers.enumerated() {
      try Task.checkCancellation()
      let entry = source.entries[source.layerEntryIndices[index]]
      let sampling = try ScalarSamplingRequest(field: entry.source.field,
        component: entry.source.component, geometry: geometry,
        depth: .init(firstOffset: layer.depthOffset, lastOffset: layer.depthOffset, sampleCount: 1),
        interpolation: .nearest, values: .stored, reduction: .mean)
      let map = try MetalPlaneNearestCoordinates(sampling)
      let next = words.addingReportingOverflow(map.wordCount)
      let bytes = next.partialValue.multipliedReportingOverflow(by: 4)
      guard !next.overflow, !bytes.overflow, bytes.partialValue <= maximumCoordinateBytes,
        UInt32(exactly: next.partialValue) != nil
      else { throw MetalContractError.resourceSizeOverflow }
      let dimensions = layer.overlay.volume.layout.dimensions
      let window = layer.overlay.mapping
      let parameters = SIMD4(Float(window.centre), Float(window.width), Float(0), Float(1))
      guard parameters.x.isFinite, parameters.y.isFinite else {
        throw MetalContractError.deviceScalarConversionNotFinite
      }
      guard parameters.y > 0, window.function != .linear || window.width == 1 || parameters.y > 1 else {
        throw MetalContractError.deviceScalarConversionInexact
      }
      let color = layer.overlay.color
      rows.append(parameters)
      rows.append(SIMD4(Float(color.red), Float(color.green), Float(color.blue), Float(color.opacity)))
      headers.append(SIMD4(UInt32(dimensions.x), UInt32(dimensions.y), UInt32(dimensions.z), map.flags))
      headers.append(SIMD4(UInt32(entry.scalarByteOffset / 4), UInt32(entry.assessmentByteOffset), UInt32(words), 0))
      headers.append(SIMD4(UInt32(window.function.rawValue) + 1, UInt32(window.polarity.rawValue), 0, 0))
      offsets.append(words)
      maps.append(map)
      words = next.partialValue
    }
    coordinates = maps; starts = offsets; coordinateWordCount = words
    vectors = rows; controls = headers
  }

  /// Relocate only address-table offsets when appended to the admitted tables.
  func relocatedControls(startWord: Int) throws -> [SIMD4<UInt32>] {
    try validateStart(startWord)
    var result = controls
    for index in coordinates.indices { result[index * 3 + 1].z += UInt32(startWord) }
    return result
  }

  @unsafe func fillCoordinates(_ buffer: any MTLBuffer, startWord: Int) throws {
    try Task.checkCancellation()
    try validateStart(startWord)
    let bytes = (startWord + coordinateWordCount).multipliedReportingOverflow(by: 4)
    guard !bytes.overflow, bytes.partialValue <= buffer.length else {
      throw MetalContractError.resourceAllocationFailed
    }
    for index in coordinates.indices {
      try unsafe coordinates[index].fill(buffer, startWord: startWord + starts[index])
    }
  }

  private func validateStart(_ startWord: Int) throws {
    let end = startWord.addingReportingOverflow(coordinateWordCount)
    guard startWord >= 0, !end.overflow, UInt32(exactly: end.partialValue) != nil else {
      throw MetalContractError.resourceSizeOverflow
    }
  }
}
