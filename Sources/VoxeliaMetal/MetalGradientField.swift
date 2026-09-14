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
    let shared = unsafe IndependentLines(samples: samples)
    // Each worker touches whole disjoint lines. No line reads another line
    // within a pass; the synchronous barrier completes one axis before the next.
    // Four fixed workers bound scratch to four longest-axis Float lines.
    let workerCount = count >= 1_048_576 ? 4 : 1
    let linesPerWorker = 256
    for axis in 0..<3 {
      let stride = strides[axis]
      let extent = extents[axis]
      let other = axis == 0 ? 1 : 0
      let last = axis == 2 ? 1 : 2
      let lineCount = extents[other] * extents[last]
      for first in Swift.stride(from: 0, to: lineCount, by: workerCount * linesPerWorker) {
        try Task.checkCancellation()
        let process: @Sendable (Int) -> Void = { worker in
          let start = first + worker * linesPerWorker
          let end = min(start + linesPerWorker, lineCount)
          guard start < end else { return }
          var line = [Float](repeating: 0, count: extent)
          for ordinal in start..<end {
            let base = count + (ordinal / extents[other]) * strides[last]
              + (ordinal % extents[other]) * strides[other]
            unsafe shared.filterLine(base: base, stride: stride, line: &line)
          }
        }
        if workerCount == 1 { process(0) }
        else { DispatchQueue.concurrentPerform(iterations: workerCount, execute: process) }
      }
    }
    try Task.checkCancellation()
  }

  /// Sendability is limited to synchronous, disjoint-line workers above.
  /// The caller owns the buffer until all workers join; the source plane is read-only.
  @unsafe
  private struct IndependentLines: @unchecked Sendable {
    let samples: UnsafeMutableBufferPointer<Float>

    @unsafe
    func filterLine(base: Int, stride: Int, line: inout [Float]) {
      for position in line.indices {
        line[position] = unsafe samples[base + position * stride]
      }
      for position in line.indices where line[position].isFinite {
        unsafe samples[base + position * stride] = filtered(line, at: position, extent: line.count)
      }
    }
  }

  @inline(__always)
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
