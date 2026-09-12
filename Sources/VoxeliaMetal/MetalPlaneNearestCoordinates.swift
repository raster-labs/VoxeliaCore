// SPDX-License-Identifier: MIT

import Metal
import VoxeliaImaging
import VoxeliaSpatial

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Geometry parameters for the existing plane kernel, never scalar or rendered
/// staging. Structural independence permits compact per-axis lookups. Coupled
/// grids use one address per sample, charged before writing the final buffer.
struct MetalPlaneNearestCoordinates {
  let bindings: [Int]
  let wordCount: Int
  private let sampler: ScalarVolumeSampler
  private let grid: ScalarSamplingGeometry
  private let depth: ScalarSamplingDepth

  init(_ request: ScalarGridSamplingRequest) throws {
    try self.init(request.samplingRequest)
  }

  init(_ request: ScalarSamplingRequest) throws {
    sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
    grid = request.geometry
    depth = request.depth
    let frame = request.field.volume.geometry.frame
    let basis = [
      [frame.xAxis.x, frame.yAxis.x, frame.zAxis.x],
      [frame.xAxis.y, frame.yAxis.y, frame.zAxis.y],
      [frame.xAxis.z, frame.yAxis.z, frame.zAxis.z],
    ]
    let lengths = [1, grid.columns, grid.rows, depth.sampleCount]
    if case .plane(let grid) = request.geometry {
    let directions = [grid.frame.xAxis, grid.frame.yAxis, grid.frame.zAxis]
    var independent = [Int]()
    for axis in 0..<3 {
      let dependencies = (0..<3).filter { input in
        let direction = directions[input]
        let components = [direction.x, direction.y, direction.z]
        return lengths[input + 1] > 1 && (0..<3).contains {
          Self.inverseMayDepend(basis, indexAxis: axis, worldAxis: $0) && components[$0] != 0
        }
      }
      independent.append(dependencies.count > 1 ? -1 : (dependencies.first.map { $0 + 1 } ?? 0))
    }
      bindings = independent.contains(-1) ? [] : independent
    } else {
      bindings = [] // Coupled rows use the already admitted complete address table.
    }
    if bindings.isEmpty {
      let (count, overflow) = grid.pixelCount.multipliedReportingOverflow(by: depth.sampleCount)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      wordCount = count
    } else {
      var count = 0
      for binding in bindings {
        let (next, overflow) = count.addingReportingOverflow(lengths[binding])
        guard !overflow else { throw MetalContractError.resourceSizeOverflow }
        count = next
      }
      wordCount = count
    }
    // Validate full world queries even when independent axis maps use a single
    // representative for the other axes. No table storage is allocated here.
    for column in [0, grid.columns - 1] {
      for row in [0, grid.rows - 1] {
        for offset in [depth.firstOffset, depth.lastOffset] {
          _ = sampler.nearestVoxelIndices(atWorldPoint: try grid.point(column: column, row: row, depthOffset: offset))
        }
      }
    }
  }

  var flags: UInt32 {
    bindings.isEmpty ? 0x100 : UInt32(bindings[0] | (bindings[1] << 2) | (bindings[2] << 4))
  }

  @unsafe
  func fill(_ buffer: any MTLBuffer, startWord: Int) throws {
    let pointer = unsafe buffer.contents().advanced(by: startWord * 4)
      .bindMemory(to: UInt32.self, capacity: wordCount)
    var output = 0
    if bindings.isEmpty {
      let dimensions = sampler.volume.layout.dimensions
      for sample in 0..<depth.sampleCount {
        for row in 0..<grid.rows {
          for column in 0..<grid.columns {
            if output & 255 == 0 { try Task.checkCancellation() }
            let indices = try indices(column: column, row: row, sample: sample)
            let address: UInt32
            if let x = indices.x, let y = indices.y, let z = indices.z {
              address = UInt32(x + y * dimensions.x + z * dimensions.x * dimensions.y)
            } else { address = .max }
            unsafe pointer[output] = address
            output += 1
          }
        }
      }
    } else {
      let lengths = [1, grid.columns, grid.rows, depth.sampleCount]
      for axis in 0..<3 {
        let binding = bindings[axis]
        for index in 0..<lengths[binding] {
          if output & 255 == 0 { try Task.checkCancellation() }
          let indices = try indices(column: binding == 1 ? index : 0,
            row: binding == 2 ? index : 0, sample: binding == 3 ? index : 0)
          let value = axis == 0 ? indices.x : (axis == 1 ? indices.y : indices.z)
          unsafe pointer[output] = value.map { UInt32($0) } ?? .max
          output += 1
        }
      }
    }
    try Task.checkCancellation()
  }

  private func indices(column: Int, row: Int, sample: Int) throws -> ScalarNearestVoxelIndices {
    let point = try grid.point(column: column, row: row, depthOffset: depth.offset(at: sample))
    return sampler.nearestVoxelIndices(atWorldPoint: point)
  }

  /// Bound the unit-basis inverse's structural support without computing a
  /// differently scaled inverse. Cancellation is a dependency, never proof of
  /// independence. The cofactor for inverse[i,j] removes basis row j/column i.
  private static func inverseMayDepend(_ basis: [[Double]], indexAxis: Int, worldAxis: Int) -> Bool {
    let rows = (0..<3).filter { $0 != worldAxis }
    let columns = (0..<3).filter { $0 != indexAxis }
    return (basis[rows[0]][columns[0]] != 0 && basis[rows[1]][columns[1]] != 0)
      || (basis[rows[0]][columns[1]] != 0 && basis[rows[1]][columns[0]] != 0)
  }
}
