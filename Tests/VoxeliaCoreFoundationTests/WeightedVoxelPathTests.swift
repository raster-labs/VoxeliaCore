// SPDX-License-Identifier: MIT
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaStorage

@Suite("Bounded weighted voxel paths")
struct WeightedVoxelPathTests {
    @Test("all nonfull binary cubes match independent Bellman-Ford costs for all connectivities")
    func exhaustiveGraphs() throws {
        for pattern in 1..<255 {
            let selected = (0..<8).filter { pattern & (1 << $0) != 0 }
            let mask = try fixture(.init(2, 2, 2), spacing: .init(2, 3, 5)) { selected.contains($0) }
            for connectivity in [VoxelConnectivity.faces, .edges, .full] {
                for weight in [0.0, 0.75, 4.0] {
                    let request = try request(mask, start: selected[0], end: selected[selected.count - 1],
                        connectivity: connectivity, weight: weight)
                    let expected = try oracle(request)
                    if expected.isFinite {
                        let result = try WeightedVoxelPathExtraction.execute(request, budget: budget())
                        #expect(abs(result.totalCost - expected) <= max(1, expected) * 1e-14)
                        try validate(result, request)
                    } else {
                        #expect(throws: WeightedVoxelPathRefusal.noPath) {
                            try WeightedVoxelPathExtraction.execute(request, budget: budget())
                        }
                    }
                }
            }
        }
    }

    @Test("larger obstacle graphs exercise queue decreases and anisotropic destination weighting")
    func obstacleGraphs() throws {
        for pattern in 0..<16 {
            let mask = try fixture(.init(5, 4, 3), spacing: .init(1, 2, 3)) {
                $0 == 0 || $0 == 58 || ($0 != 59 && ($0 * 17 + pattern * 13) % 23 > 4)
            }
            for connectivity in [VoxelConnectivity.faces, .edges, .full] {
                let request = try request(mask, start: 0, end: 58, connectivity: connectivity, weight: 4)
                let expected = try oracle(request)
                if expected.isFinite {
                    let actual = try WeightedVoxelPathExtraction.execute(request, budget: budget())
                    #expect(abs(actual.totalCost - expected) <= max(1, expected) * 1e-14)
                    try validate(actual, request)
                } else {
                    #expect(throws: WeightedVoxelPathRefusal.noPath) {
                        try WeightedVoxelPathExtraction.execute(request, budget: budget())
                    }
                }
            }
        }
    }

    @Test("preserved straight tube and disconnected tubes retain their original geometric expectations")
    func legacyVectors() throws {
        let tube = try fixture(.init(7, 7, 10)) {
            abs($0 % 7 - 3) <= 2 && abs(($0 / 7) % 7 - 3) <= 2
        }
        let request = try request(tube, start: 24, end: 9 * 49 + 24, weight: 4)
        let result = try WeightedVoxelPathExtraction.execute(request, budget: budget())
        #expect(result.indices == (0..<10).map { .init(x: 3, y: 3, z: $0) })
        #expect(result.totalCost == 9)
        let disconnected = try fixture(.init(13, 7, 5)) {
            let x = $0 % 13, y = ($0 / 13) % 7
            return (abs(x - 2) <= 1 || abs(x - 10) <= 1) && abs(y - 3) <= 1
        }
        let absent = try self.request(disconnected, start: (2 * 7 + 3) * 13 + 2,
            end: (2 * 7 + 3) * 13 + 10, weight: 4)
        #expect(throws: WeightedVoxelPathRefusal.noPath) {
            try WeightedVoxelPathExtraction.execute(absent, budget: budget())
        }
    }

    @Test("equal costs select the lower flat predecessor; identical seeds return exactly one point")
    func tiesAndSameSeed() throws {
        let mask = try fixture(.init(2, 2, 2)) { $0 != 7 }
        let request = try request(mask, start: 0, end: 3, connectivity: .faces)
        let first = try WeightedVoxelPathExtraction.execute(request, budget: budget())
        #expect(first.indices == [.init(x: 0, y: 0, z: 0), .init(x: 1, y: 0, z: 0), .init(x: 1, y: 1, z: 0)])
        for _ in 0..<100 {
            let next = try WeightedVoxelPathExtraction.execute(request, budget: budget())
            #expect(next.indices == first.indices && next.totalCost == first.totalCost)
            #expect(next.neighborCount == first.neighborCount && next.heapComparisonCount == first.heapComparisonCount)
        }
        let same = try self.request(mask, start: 2, end: 2)
        let single = try WeightedVoxelPathExtraction.execute(same, budget: budget())
        #expect(single.indices == [same.start] && single.totalCost == 0)
        #expect(single.neighborCount == 0)
    }

    @Test("complete storage and work admission; exact budgets preserve output and identity")
    func budgets() throws {
        let mask = try fixture(.init(2, 2, 2)) { $0 != 7 }
        let request = try request(mask, start: 0, end: 3, connectivity: .faces)
        let generous = try WeightedVoxelPathExtraction.execute(request, budget: budget())
        let f = generous.footprint
        #expect(f.outputBytes == 7 * MemoryLayout<VoxelSelectionSeed>.stride)
        #expect(f.workingBytes == 8 * (MemoryLayout<Double>.stride + 3 * MemoryLayout<Int>.stride))
        let values = [8, f.outputBytes, f.workingBytes, f.frontierCapacity,
            f.pathCapacity, f.maximumNeighborCount, f.maximumHeapComparisonCount]
        let exact = try WeightedVoxelPathExtraction.execute(request, budget: budget(values))
        #expect(exact.indices == generous.indices && exact.requestIdentity == generous.requestIdentity)
        for field in [0, 1, 2, 5, 6] {
            var reduced = values; reduced[field] -= 1
            #expect(throws: WeightedVoxelPathRefusal.budgetExceeded) {
                try WeightedVoxelPathExtraction.execute(request, budget: budget(reduced))
            }
        }
        var frontier = values; frontier[3] = 1
        #expect(throws: WeightedVoxelPathRefusal.frontierLimitExceeded) {
            try WeightedVoxelPathExtraction.execute(request, budget: budget(frontier))
        }
        var path = values; path[4] = 1
        #expect(throws: WeightedVoxelPathRefusal.pathLimitExceeded) {
            try WeightedVoxelPathExtraction.execute(request, budget: budget(path))
        }
        for field in values.indices {
            var invalid = values; invalid[field] = 0
            #expect(throws: WeightedVoxelPathRefusal.invalidBudget) { try budget(invalid) }
        }
    }

    @Test("requests reject wrong source, frame, content, excluded seeds and invalid preferences")
    func validationAndIdentity() throws {
        let mask = try fixture(.init(3, 3, 2)) { $0 > 0 }
        let first = try request(mask, start: 1, end: 17)
        for other in [try fixture(.init(3, 3, 2), source: 2) { $0 > 0 },
                      try fixture(.init(3, 3, 2), reflected: true) { $0 > 0 },
                      try fixture(.init(3, 3, 2)) { $0 > 1 }] {
            #expect(throws: WeightedVoxelPathRefusal.mismatchedDistanceField) {
                try WeightedVoxelPathRequest(mask: other, distanceField: first.distanceField,
                    start: first.start, end: first.end, connectivity: .full, distancePreference: 0)
            }
        }
        for weight in [-1.0, .nan, .infinity] {
            #expect(throws: WeightedVoxelPathRefusal.invalidPreference) {
                try request(mask, start: 1, end: 17, weight: weight)
            }
        }
        for seed in [VoxelSelectionSeed(x: -1, y: 0, z: 0), .init(x: Int.max, y: 0, z: 0), .init(x: 0, y: 0, z: 0)] {
            #expect(throws: WeightedVoxelPathRefusal.excludedSeed) {
                try WeightedVoxelPathRequest(mask: mask, distanceField: first.distanceField,
                    start: seed, end: first.end, connectivity: .full, distancePreference: 0)
            }
        }
        let empty = try fixture(.init(2, 1, 1)) { _ in false }
        #expect(throws: WeightedVoxelPathRefusal.excludedSeed) { try request(empty, start: 0, end: 1) }
        for changed in [try request(mask, start: 2, end: 17), try request(mask, start: 1, end: 16),
                        try request(mask, start: 1, end: 17, weight: 1),
                        try request(mask, start: 1, end: 17, connectivity: .faces)] {
            #expect(first.contentIdentity != changed.contentIdentity)
        }
        #expect(try request(mask, start: 1, end: 17, weight: -0.0).contentIdentity == first.contentIdentity)
        let mirrored = try fixture(.init(3, 3, 2), reflected: true) { $0 > 0 }
        let a = try WeightedVoxelPathExtraction.execute(first, budget: budget())
        let b = try WeightedVoxelPathExtraction.execute(request(mirrored, start: 1, end: 17), budget: budget())
        #expect(a.indices == b.indices && a.totalCost == b.totalCost && a.requestIdentity != b.requestIdentity)
        #expect(a.maskFieldIdentity == mask.fieldIdentity && a.distanceFieldIdentity == first.distanceField.requestIdentity)
    }

    @Test("finite preferences can still overflow physical edge costs and must refuse")
    func unrepresentableCost() throws {
        let mask = try fixture(.init(4, 3, 1), spacing: .init(10, 10, 10)) { $0 % 4 > 0 }
        let request = try request(mask, start: 3, end: 1, connectivity: .faces, weight: .greatestFiniteMagnitude)
        #expect(throws: WeightedVoxelPathRefusal.unrepresentableCost) {
            try WeightedVoxelPathExtraction.execute(request, budget: budget())
        }
    }

    @Test("destination weighting is directed and nonadvancing cumulative cost refuses")
    func directedCostsAndPrecision() throws {
        let mask = try fixture(.init(5, 1, 1)) { $0 > 0 }
        let forward = try request(mask, start: 1, end: 4, weight: 4)
        let reverse = try request(mask, start: 4, end: 1, weight: 4)
        #expect(try WeightedVoxelPathExtraction.execute(forward, budget: budget()).totalCost == 6)
        #expect(try WeightedVoxelPathExtraction.execute(reverse, budget: budget()).totalCost == 9)
        let stalled = try request(mask, start: 1, end: 4, weight: 1e300)
        #expect(throws: WeightedVoxelPathRefusal.unrepresentableCost) {
            try WeightedVoxelPathExtraction.execute(stalled, budget: budget())
        }
        let limit = try budget([5, 4 * MemoryLayout<VoxelSelectionSeed>.stride, 160, 5, 4, 130, 2000])
        let exact = try WeightedVoxelPathExtraction.execute(forward, budget: limit)
        #expect(exact.indices.count == 4)
    }

    @Test("actor-ordered cancellation refuses before allocation and publication")
    @MainActor
    func cancellation() async throws {
        let mask = try fixture(.init(3, 3, 2)) { $0 != 0 }
        let request = try request(mask, start: 1, end: 17)
        let task = Task { try WeightedVoxelPathExtraction.execute(request, budget: budget()) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func validate(_ result: WeightedVoxelPath, _ request: WeightedVoxelPathRequest) throws {
        #expect(result.indices.first == request.start && result.indices.last == request.end)
        #expect(Set(result.indices).count == result.indices.count)
        for point in result.indices { #expect(try request.mask.contains(x: point.x, y: point.y, z: point.z)) }
        for pair in zip(result.indices, result.indices.dropFirst()) {
            let delta = [abs(pair.0.x - pair.1.x), abs(pair.0.y - pair.1.y), abs(pair.0.z - pair.1.z)]
            #expect(delta.max() == 1)
            #expect(request.connectivity != .faces || delta.reduce(0, +) == 1)
            #expect(request.connectivity != .edges || delta.reduce(0, +) <= 2)
        }
        #expect(result.neighborCount <= result.footprint.maximumNeighborCount)
        #expect(result.heapComparisonCount <= result.footprint.maximumHeapComparisonCount)
        #expect(result.peakFrontierCount <= result.footprint.frontierCapacity)
    }

    /// Independent graph enumeration and Bellman-Ford relaxation: no heap,
    /// predecessor or production distance-field magnitude is used by the oracle.
    private func oracle(_ request: WeightedVoxelPathRequest) throws -> Double {
        let size = request.mask.geometry.dimensions
        let points = (0..<size.voxelCount).map { coordinate($0, size) }
        let selected = try points.map { try request.mask.contains(x: $0.x, y: $0.y, z: $0.z) }
        let spacing = request.mask.geometry.spacing
        func squared(_ a: VoxelSelectionSeed, _ b: VoxelSelectionSeed) -> Double {
            let x = Double(a.x - b.x) * spacing.x, y = Double(a.y - b.y) * spacing.y
            let z = Double(a.z - b.z) * spacing.z
            return (x * x + y * y) + z * z
        }
        let radii = points.map { p in
            points.indices.filter { !selected[$0] }.map { squared(p, points[$0]) }.min()?.squareRoot() ?? 0
        }
        let maximum = radii.max() ?? 0
        var edges: [(Int, Int, Double)] = []
        for i in points.indices where selected[i] {
            for j in points.indices where selected[j] && i != j {
                let a = points[i], b = points[j]
                let dx = abs(a.x - b.x), dy = abs(a.y - b.y), dz = abs(a.z - b.z)
                let order = dx + dy + dz
                if max(dx, max(dy, dz)) != 1 { continue }
                if request.connectivity == .faces && order != 1 { continue }
                if request.connectivity == .edges && order > 2 { continue }
                let cost = squared(a, b).squareRoot() * (1 + request.distancePreference * (maximum - radii[j]) / maximum)
                edges.append((i, j, cost))
            }
        }
        var cost = [Double](repeating: .infinity, count: points.count)
        let start = (request.start.z * size.y + request.start.y) * size.x + request.start.x
        let end = (request.end.z * size.y + request.end.y) * size.x + request.end.x
        cost[start] = 0
        for _ in 1..<points.count {
            var next = cost
            for (i, j, edge) in edges { next[j] = min(next[j], cost[i] + edge) }
            if next == cost { break }
            cost = next
        }
        return cost[end]
    }

    private func coordinate(_ index: Int, _ size: VolumeDimensions) -> VoxelSelectionSeed {
        .init(x: index % size.x, y: index / size.x % size.y, z: index / (size.x * size.y))
    }

    private func request(_ mask: BinaryVoxelMask, start: Int, end: Int,
                         connectivity: VoxelConnectivity = .full, weight: Double = 0) throws -> WeightedVoxelPathRequest {
        let field = try BinaryMaskDistanceTransform.execute(mask, budget: .init(maximumVoxelCount: 1_000_000,
            maximumOutputBytes: 16_000_000, maximumWorkingBytes: 1_000_000, maximumPredicateCount: 100_000_000))
        return try .init(mask: mask, distanceField: field, start: coordinate(start, mask.geometry.dimensions),
            end: coordinate(end, mask.geometry.dimensions), connectivity: connectivity, distancePreference: weight)
    }

    private func budget(_ values: [Int] = [1_000_000, 24_000_000, 32_000_000, 1_000_000,
                                         1_000_000, 26_000_000, 2_000_000_000]) throws -> WeightedVoxelPathBudget {
        try .init(maximumVoxelCount: values[0], maximumOutputBytes: values[1], maximumWorkingBytes: values[2],
            maximumFrontierCount: values[3], maximumPathCount: values[4], maximumNeighborCount: values[5],
            maximumHeapComparisonCount: values[6])
    }

    private func fixture(_ size: SIMD3<Int>, spacing: SIMD3<Double> = .init(1, 1, 1), source: UInt8 = 1,
                         reflected: Bool = false, selected: (Int) -> Bool) throws -> BinaryVoxelMask {
        let dimensions = try VolumeDimensions(x: size.x, y: size.y, z: size.z)
        let geometry = try VoxelCenterGeometry(dimensions: dimensions, origin: .init(x: 32, y: -16, z: 8),
            xDirection: .init(x: reflected ? -1 : 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: spacing.x, y: spacing.y, z: spacing.z))
        var bits = [UInt8](repeating: 0, count: BinaryVoxelMask.packedByteCount(for: dimensions))
        for index in 0..<dimensions.voxelCount where selected(index) { bits[index / 8] |= UInt8(1) << (index % 8) }
        return try .init(packedBits: ImmutableByteStorage(adopting: bits, budget: .init(maximumBytes: bits.count)),
            geometry: geometry, sourceIdentity: .init(domain: .init("voxelia.validation.weighted-path"), canonicalPayload: [source]))
    }
}
