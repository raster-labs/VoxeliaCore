// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaRendering
@testable import VoxeliaMetal

@Suite("Exact bounded parallel gradient preparation", .serialized)
struct GradientFieldPreparationPerformanceTests {
  @Test("bitwise predecessor equivalence across workers, small axes, exclusions and extreme values")
  func exactPredecessor() throws {
    for size in [(2, 2, 2), (9, 8, 7), (17, 5, 11), (129, 128, 65)] {
      let dimensions = try VolumeDimensions(x: size.0, y: size.1, z: size.2)
      var state: UInt32 = 0x59463a21
      let values: [Float] = (0..<dimensions.voxelCount).map { index in
        state = state &* 1_664_525 &+ 1_013_904_223
        switch index % 37 {
        case 0: return MetalScalarSampleEncoding.excluded
        case 1: return -0.0
        case 2: return Float.greatestFiniteMagnitude
        case 3: return -Float.greatestFiniteMagnitude
        default:
          let value = Float(bitPattern: state)
          return value.isFinite ? value : 0.1
        }
      }
      var expected = values + [Float](repeating: 0, count: values.count)
      try unsafe expected.withUnsafeMutableBufferPointer {
        try unsafe PreviousGradientField.prepare(samples: $0, dimensions: dimensions, filter: .binomialSevenTap)
      }
      for _ in 0..<2 {
        var actual = values + [Float](repeating: 0, count: values.count)
        try unsafe actual.withUnsafeMutableBufferPointer {
          try unsafe MetalGradientField.prepare(samples: $0, dimensions: dimensions, filter: .binomialSevenTap)
        }
        #expect(zip(actual, expected).allSatisfy { $0.bitPattern == $1.bitPattern })
        #expect(zip(actual.prefix(values.count), values).allSatisfy { $0.bitPattern == $1.bitPattern })
      }
    }
  }

  @Test("cancelled preparation refuses before modifying the resident buffer")
  func cancelledPreparation() async throws {
    let task = Task {
      while !Task.isCancelled { await Task.yield() }
      let dimensions = try VolumeDimensions(x: 16, y: 16, z: 16)
      var values = [Float](repeating: 17, count: dimensions.voxelCount * 2)
      #expect(throws: CancellationError.self) {
        try unsafe values.withUnsafeMutableBufferPointer {
          try unsafe MetalGradientField.prepare(samples: $0, dimensions: dimensions, filter: .binomialSevenTap)
        }
      }
      #expect(values.allSatisfy { $0 == 17 })
    }
    task.cancel()
    try await task.value
  }
}

// Frozen Core be5f017f implementation: exact arithmetic reference only.
// Production uses MetalGradientField; this reference must never become a runtime path.
private enum PreviousGradientField {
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
