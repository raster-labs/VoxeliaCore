// SPDX-License-Identifier: MIT
import Testing
@testable import VoxeliaImaging

@Suite("Exact support span components")
struct ScalarSupportComponentsTests {
  @Test("span labels match independent pairwise connectivity", arguments: 0..<24)
  func equivalence(seed: Int) throws {
    let d = try VolumeDimensions(x: 7, y: 6, z: 5)
    var random = UInt64(seed + 1)
    let flags: [UInt8] = (0..<d.voxelCount).map { index in
      random = random &* 6364136223846793005 &+ 1
      if seed == 0 { return 0 }
      if seed == 1 { return 3 }
      if seed == 2 { return index % 2 == 0 ? 1 : 0 }
      return random >> 60 < UInt64(seed % 12 + 1) ? (random & 1 == 0 ? 1 : 3) : 0
    }
    let actual = try ScalarSupportComponents.label(flags, dimensions: d)
    let expected = reference(flags, dimensions: d)
    #expect(actual.labels == expected.labels)
    #expect(actual.sizes == expected.sizes)
    #expect(actual.denseCounts == expected.denseCounts)
    #expect(actual.faces == expected.faces)
    #expect(actual.queuedSpanCount <= flags.filter { $0 != 0 }.count)
  }

  @Test("solid components queue rows rather than all their voxels")
  func queueBound() throws {
    let d = try VolumeDimensions(x: 64, y: 32, z: 16)
    let result = try ScalarSupportComponents.label(Array(repeating: 3, count: d.voxelCount), dimensions: d)
    #expect(result.sizes == [d.voxelCount] && result.denseCounts == [d.voxelCount])
    #expect(result.faces == [63] && result.queuedSpanCount == d.y * d.z)
  }

  @Test("thin fields retain 26-connectivity and malformed storage refuses", arguments: 1...3)
  func thin(axis: Int) throws {
    let d = try VolumeDimensions(x: axis == 1 ? 1 : 5, y: axis == 2 ? 1 : 5, z: axis == 3 ? 1 : 5)
    let flags: [UInt8] = (0..<d.voxelCount).map { $0 % 3 == 0 ? 0 : 3 }
    #expect(try ScalarSupportComponents.label(flags, dimensions: d).labels == reference(flags, dimensions: d).labels)
    #expect(throws: (any Error).self) { try ScalarSupportComponents.label([], dimensions: d) }
  }

  @Test("cancelled labelling does not publish components")
  func cancellation() async throws {
    let d = try VolumeDimensions(x: 10, y: 10, z: 10)
    let task = Task {
      unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
      return try ScalarSupportComponents.label(Array(repeating: 3, count: d.voxelCount), dimensions: d)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  /// Pairwise Chebyshev-distance union-find: no scanline or traversal queue.
  private func reference(_ flags: [UInt8], dimensions d: VolumeDimensions) -> ScalarSupportComponents.Result {
    var parents = Array(flags.indices)
    func root(_ index: Int) -> Int {
      var node = index
      while parents[node] != node { node = parents[node] }
      return node
    }
    func point(_ index: Int) -> (Int, Int, Int) { (index % d.x, index / d.x % d.y, index / (d.x * d.y)) }
    for a in flags.indices where flags[a] != 0 {
      let p = point(a)
      for b in (a + 1)..<flags.count where flags[b] != 0 {
        let q = point(b)
        if abs(p.0 - q.0) <= 1 && abs(p.1 - q.1) <= 1 && abs(p.2 - q.2) <= 1 {
          let ra = root(a), rb = root(b)
          parents[max(ra, rb)] = min(ra, rb)
        }
      }
    }
    var result = ScalarSupportComponents.Result(labels: Array(repeating: 0, count: flags.count))
    var ids: [Int: Int] = [:]
    for index in flags.indices where flags[index] != 0 {
      let component = root(index)
      if ids[component] == nil {
        ids[component] = ids.count
        result.sizes.append(0); result.denseCounts.append(0); result.faces.append(0)
      }
      let id = ids[component]!
      result.labels[index] = Int32(id + 1)
      result.sizes[id] += 1
      if flags[index] & 2 != 0 { result.denseCounts[id] += 1 }
      let p = point(index)
      if p.0 == 0 { result.faces[id] |= 1 }
      if p.0 == d.x - 1 { result.faces[id] |= 2 }
      if p.1 == 0 { result.faces[id] |= 4 }
      if p.1 == d.y - 1 { result.faces[id] |= 8 }
      if p.2 == 0 { result.faces[id] |= 16 }
      if p.2 == d.z - 1 { result.faces[id] |= 32 }
    }
    return result
  }
}
