// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaImaging
import VoxeliaRendering

/// The first plane is always the exact calibrated source. An explicitly
/// admitted second plane supplies gradients only, never classification.
/// Filtering uses one bounded line of scratch rather than a volume copy.
enum MetalGradientField {
  static func storedSampleCount(_ count: Int, filter: RenderGradientFieldFilter) throws -> Int {
    let (result, overflow) = count.multipliedReportingOverflow(by: filter == .none ? 1 : 2)
    guard count > 0, !overflow else { throw MetalContractError.resourceSizeOverflow }
    return result
  }

  @unsafe
  static func prepare(
    samples: UnsafeMutableBufferPointer<Float>,
    dimensions: VolumeDimensions,
    filter: RenderGradientFieldFilter
  ) throws {
    let count = dimensions.voxelCount
    guard samples.count == (try storedSampleCount(count, filter: filter)) else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    guard filter != .none else { return }
    for index in 0..<count {
      if index % 65_536 == 0 { try Task.checkCancellation() }
      unsafe samples[count + index] = samples[index]
    }
    let extents = [dimensions.x, dimensions.y, dimensions.z]
    let strides = [1, dimensions.x, dimensions.x * dimensions.y]
    var line = [Float](repeating: 0, count: max(dimensions.x, dimensions.y, dimensions.z))
    // Axis order is part of the definition where exclusion changes coverage.
    // Each pass leaves excluded centres untouched and renormalizes included
    // neighbours. A later pass cannot fill a hole or read across it as data.
    for axis in 0..<3 {
      let stride = strides[axis]
      let extent = extents[axis]
      let other = (axis + 1) % 3
      let last = (axis + 2) % 3
      for outer in 0..<extents[last] {
        try Task.checkCancellation()
        for inner in 0..<extents[other] {
          let base = count + outer * strides[last] + inner * strides[other]
          for position in 0..<extent {
            line[position] = unsafe samples[base + position * stride]
          }
          for position in 0..<extent where line[position].isFinite {
            unsafe samples[base + position * stride] = filtered(line, at: position, extent: extent)
          }
        }
      }
    }
  }

  private static func filtered(_ line: [Float], at position: Int, extent: Int) -> Float {
    let weights: [Double] = [1, 6, 15, 20, 15, 6, 1]
    let anchor = Double(line[position])
    var difference = 0.0
    var coverage = 0.0
    for tap in 0..<7 {
      let value = Double(line[min(max(position + tap - 3, 0), extent - 1)])
      if value.isFinite {
        difference += (value - anchor) * weights[tap]
        coverage += weights[tap]
      }
    }
    // The included centre guarantees positive coverage. Relative Double
    // arithmetic preserves exact constants and bounds finite Float inputs.
    return Float(anchor + difference / coverage)
  }
}
