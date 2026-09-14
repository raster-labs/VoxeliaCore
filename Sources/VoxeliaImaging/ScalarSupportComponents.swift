// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
#error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
#error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

/// Exact 26-connected components. Queue one fully labelled horizontal run,
/// rather than retaining every visited voxel of a component.
enum ScalarSupportComponents {
  struct Result {
    var labels: [Int32]
    var sizes: [Int] = []
    var denseCounts: [Int] = []
    var faces: [UInt8] = []
    var queuedSpanCount = 0
  }

  static func label(_ flags: [UInt8], dimensions: VolumeDimensions) throws -> Result {
    guard flags.count == dimensions.voxelCount, flags.count < Int(Int32.max) else {
      throw ImagingContractError.invalidExclusionPolicy
    }
    var state = State(flags: flags, dimensions: dimensions,
      result: Result(labels: Array(repeating: 0, count: flags.count)))
    return try state.run()
  }

  private struct State {
    let flags: [UInt8]
    let dimensions: VolumeDimensions
    var result: Result
    var queue: [Int32] = []
    var size = 0
    var dense = 0
    var touched: UInt8 = 0

    mutating func run() throws -> Result {
      let nx = dimensions.x
      let ny = dimensions.y
      let plane = nx * ny
      for seed in flags.indices {
        if seed & 0xFFFF == 0 { try Task.checkCancellation() }
        guard flags[seed] != 0, result.labels[seed] == 0 else { continue }
        let label = Int32(result.sizes.count + 1)
        size = 0; dense = 0; touched = 0
        queue.removeAll(keepingCapacity: true)
        _ = try discover(seed, label: label)
        var head = 0
        while head < queue.count {
          try Task.checkCancellation()
          let start = Int(queue[head])
          head += 1
          let x = start % nx
          let y = (start / nx) % ny
          let z = start / plane
          var end = start
          while end + 1 < start - x + nx, result.labels[end + 1] == label {
            end += 1
            if end & 0xFFFF == 0 { try Task.checkCancellation() }
          }
          let lower = max(0, x - 1)
          let upper = min(nx - 1, end % nx + 1)
          for dz in -1...1 where (0..<dimensions.z).contains(z + dz) {
            for dy in -1...1 where (0..<ny).contains(y + dy) && (dy != 0 || dz != 0) {
              let row = ((z + dz) * ny + y + dy) * nx
              var column = lower
              while column <= upper {
                let index = row + column
                if flags[index] != 0, result.labels[index] == 0 {
                  column = try discover(index, label: label) - row + 1
                } else { column += 1 }
              }
            }
          }
        }
        result.sizes.append(size); result.denseCounts.append(dense); result.faces.append(touched)
      }
      return result
    }

    /// Label the complete run before enqueueing it. Neighbour scans may enter
    /// anywhere in a run, but cannot enqueue it twice or cross an empty voxel.
    mutating func discover(_ seed: Int, label: Int32) throws -> Int {
      try Task.checkCancellation()
      let nx = dimensions.x
      let ny = dimensions.y
      let row = (seed / nx) * nx
      var first = seed
      while first > row, flags[first - 1] != 0, result.labels[first - 1] == 0 {
        first -= 1
        if first & 0xFFFF == 0 { try Task.checkCancellation() }
      }
      var last = seed
      while last + 1 < row + nx, flags[last + 1] != 0, result.labels[last + 1] == 0 {
        last += 1
        if last & 0xFFFF == 0 { try Task.checkCancellation() }
      }
      for index in first...last {
        if index & 0xFFFF == 0 { try Task.checkCancellation() }
        result.labels[index] = label
        size += 1
        if flags[index] & 2 != 0 { dense += 1 }
      }
      let y = (seed / nx) % ny
      let z = seed / (nx * ny)
      if first == row { touched |= 1 }
      if last == row + nx - 1 { touched |= 2 }
      if y == 0 { touched |= 4 }
      if y == ny - 1 { touched |= 8 }
      if z == 0 { touched |= 16 }
      if z == dimensions.z - 1 { touched |= 32 }
      queue.append(Int32(first))
      result.queuedSpanCount += 1
      return last
    }
  }
}
