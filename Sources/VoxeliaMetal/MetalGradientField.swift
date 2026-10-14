// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import Dispatch
import VoxeliaImaging
import VoxeliaRendering

/// The first plane is always the exact calibrated source. An explicitly
/// admitted second plane supplies gradients only, never classification.
/// Filtering uses bounded per-worker line scratch rather than a volume copy.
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
    let shared = unsafe IndependentLines(samples: samples)
    // Axis order is part of the definition where exclusion changes coverage.
    // Each pass leaves excluded centres untouched and renormalizes included
    // neighbours. A later pass cannot fill a hole or read across it as data.
    // Each worker touches whole disjoint lines; synchronous barrier completes
    // one axis before the next. Four workers bound scratch to four lines.
    let workerCount = count >= 1_048_576 ? 4 : 1
    let linesPerWorker = 256
    for axis in 0..<3 {
      let stride = strides[axis]
      let extent = extents[axis]
      let other = (axis + 1) % 3
      let last = (axis + 2) % 3
      let otherExtent = extents[other]
      let otherStride = strides[other]
      let lastStride = strides[last]
      let lineCount = otherExtent * extents[last]
      for first in Swift.stride(from: 0, to: lineCount, by: workerCount * linesPerWorker) {
        try Task.checkCancellation()
        let process: @Sendable (Int) -> Void = { worker in
          let start = first + worker * linesPerWorker
          let end = min(start + linesPerWorker, lineCount)
          guard start < end else { return }
          var line = [Float](repeating: 0, count: extent)
          for ordinal in start..<end {
            let base = count + (ordinal / otherExtent) * lastStride
              + (ordinal % otherExtent) * otherStride
            unsafe shared.filterLine(base: base, stride: stride, line: &line)
          }
        }
        if workerCount == 1 {
          process(0)
        } else {
          DispatchQueue.concurrentPerform(iterations: workerCount, execute: process)
        }
      }
    }
    try Task.checkCancellation()
  }

  @unsafe
  private struct IndependentLines: @unchecked Sendable {
    let samples: UnsafeMutableBufferPointer<Float>

    @unsafe
    func filterLine(base: Int, stride: Int, line: inout [Float]) {
      let extent = line.count
      for position in 0..<extent {
        line[position] = unsafe samples[base + position * stride]
      }
      for position in 0..<extent where line[position].isFinite {
        unsafe samples[base + position * stride] = filtered(line, at: position, extent: extent)
      }
    }
  }

  @inline(__always)
  private static func filtered(_ line: [Float], at position: Int, extent: Int) -> Float {
    let weights: (Double, Double, Double, Double, Double, Double, Double) = (1, 6, 15, 20, 15, 6, 1)
    let anchor = Double(line[position])
    var difference = 0.0
    var coverage = 0.0
    @inline(__always)
    func accumulate(_ offset: Int, _ weight: Double) {
      let value = Double(line[min(max(position + offset, 0), extent - 1)])
      if value.isFinite {
        difference += (value - anchor) * weight
        coverage += weight
      }
    }
    accumulate(-3, weights.0)
    accumulate(-2, weights.1)
    accumulate(-1, weights.2)
    accumulate(0, weights.3)
    accumulate(1, weights.4)
    accumulate(2, weights.5)
    accumulate(3, weights.6)
    // The included centre guarantees positive coverage. Relative Double
    // arithmetic preserves exact constants and bounds finite Float inputs.
    return Float(anchor + difference / coverage)
  }
}
