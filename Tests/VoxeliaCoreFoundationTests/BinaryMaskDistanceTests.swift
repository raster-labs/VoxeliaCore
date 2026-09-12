// SPDX-License-Identifier: MIT
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Bounded spacing-metric mask distance")
struct BinaryMaskDistanceTests {
    @Test("all binary cubes agree with independent integer nearest-background enumeration")
    func exhaustiveCubes() throws {
        for weights in [SIMD3<Int>(1, 1, 1), .init(1, 2, 3), .init(3, 2, 1)] {
            for bits in 0..<255 {
                let mask = try fixture(.init(2, 2, 2), spacing: .init(Double(weights.x), Double(weights.y),
                    Double(weights.z))) { bits & (1 << $0) != 0 }
                let actual = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
                for point in 0..<8 {
                    let p = coordinate(point, .init(2, 2, 2))
                    var best = -1, cost = Int.max
                    for candidate in 0..<8 where bits & (1 << candidate) == 0 {
                        let other = coordinate(candidate, .init(2, 2, 2))
                        var squared = 0
                        for axis in 0..<3 {
                            let delta = (other[axis] - p[axis]) * weights[axis]
                            squared += delta * delta
                        }
                        if squared < cost { best = candidate; cost = squared }
                    }
                    #expect(actual.nearestBackgroundIndices[point] == best)
                    #expect(actual.squaredDistances[point] == Double(cost))
                }
                #expect(actual.predicateCount <= actual.footprint.maximumPredicateCount)
            }
        }
    }

    @Test("longer dense and sparse envelopes agree with exhaustive anisotropic distances")
    func longerEnvelopes() throws {
        for size in [SIMD3<Int>(9, 7, 5), .init(1, 13, 7), .init(11, 1, 3)] {
            let count = size.x * size.y * size.z
            for pattern in 0..<12 {
                let background = (0..<count).filter { $0 == 0 || ($0 * 37 + pattern * 17) % 61 < pattern % 7 + 1 }
                let membership = Set(background)
                let mask = try fixture(size, spacing: .init(2, 3, 5)) { !membership.contains($0) }
                let actual = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
                for index in 0..<count {
                    let point = coordinate(index, size)
                    var cost = Int.max, winner = -1
                    for candidate in background {
                        let site = coordinate(candidate, size)
                        let x = (point.x - site.x) * 2
                        let y = (point.y - site.y) * 3
                        let z = (point.z - site.z) * 5
                        let squared = x * x + y * y + z * z
                        if squared < cost { cost = squared; winner = candidate }
                    }
                    #expect(actual.nearestBackgroundIndices[index] == winner)
                    #expect(actual.squaredDistances[index] == Double(cost))
                }
                #expect(actual.predicateCount <= actual.footprint.maximumPredicateCount)
            }
        }
    }

    @Test("anisotropic wall and finite interval match independent closed forms")
    func analyticDistances() throws {
        let wall = try fixture(.init(5, 3, 3), spacing: .init(2, 1, 1)) { $0 % 5 > 0 }
        let field = try BinaryMaskDistanceTransform.execute(wall, budget: budget())
        for index in field.squaredDistances.indices {
            let column = index % 5
            #expect(field.squaredDistances[index] == Double(column * column * 4))
            #expect(field.nearestBackgroundIndices[index] == index - column)
        }
        let interval = try fixture(.init(4, 1, 1)) { $0 == 1 || $0 == 2 }
        let result = try BinaryMaskDistanceTransform.execute(interval, budget: budget())
        #expect(result.squaredDistances == [0, 1, 1, 0])
        #expect(result.nearestBackgroundIndices == [0, 0, 3, 3])
    }

    @Test("exact nearest order survives distances whose rounded magnitudes are equal")
    func roundedMagnitudeTie() throws {
        let mask = try fixture(.init(2, 2, 1), spacing: .init(0x1p27, 1, 1)) { $0 % 2 == 1 }
        let result = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
        #expect(result.squaredDistances == [0, 0x1p54, 0, 0x1p54])
        #expect(result.nearestBackgroundIndices == [0, 0, 2, 2])
        let large = (1 << 53)
        #expect(SquaredIndexDistanceOrder.compare(.init(large, 0, 0), .init(large + 1, 0, 0),
            at: .init(large + 1, 0, 0), scale: .init(1, 1, 1)) == 1)
        #expect(SquaredIndexDistanceOrder.compare(.init(0, 0, 0), .init(2, 0, 0),
            at: .init(1, 0, 0), scale: .init(1e-200, 1, 1)) == 0)
    }

    @Test("empty selection is zero; a full mask has no invented outside-grid background")
    func absentBackground() throws {
        let empty = try fixture(.init(3, 2, 1)) { _ in false }
        let result = try BinaryMaskDistanceTransform.execute(empty, budget: budget())
        #expect(result.squaredDistances == [Double](repeating: 0, count: 6))
        #expect(result.nearestBackgroundIndices == Array(0..<6))
        let full = try fixture(.init(3, 2, 1)) { _ in true }
        #expect(throws: BinaryMaskDistanceRefusal.noBackground) {
            try BinaryMaskDistanceTransform.execute(full, budget: budget())
        }
    }

    @Test("complete output, line scratch and predicate work are admitted before execution")
    func boundsAndIdentity() throws {
        let mask = try fixture(.init(5, 7, 3)) { $0 % 5 != 0 }
        let footprint = try BinaryMaskDistanceTransform.preflight(mask, budget: budget())
        #expect(footprint.outputBytes == 105 * 16)
        #expect(footprint.workingBytes == 7 * 16 + SquaredIndexDistanceOrder.maximumScratchBytes)
        let exact = try BinaryMaskDistanceBudget(maximumVoxelCount: 105,
            maximumOutputBytes: footprint.outputBytes, maximumWorkingBytes: footprint.workingBytes,
            maximumPredicateCount: footprint.maximumPredicateCount)
        let first = try BinaryMaskDistanceTransform.execute(mask, budget: exact)
        let generous = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
        #expect(first.requestIdentity == generous.requestIdentity && first.maskFieldIdentity == mask.fieldIdentity)
        #expect(first.squaredDistances == generous.squaredDistances)
        for field in 0..<4 {
            let values = [105, footprint.outputBytes, footprint.workingBytes, footprint.maximumPredicateCount]
            var reduced = values; reduced[field] -= 1
            let limit = try BinaryMaskDistanceBudget(maximumVoxelCount: reduced[0], maximumOutputBytes: reduced[1],
                maximumWorkingBytes: reduced[2], maximumPredicateCount: reduced[3])
            #expect(throws: BinaryMaskDistanceRefusal.budgetExceeded) {
                try BinaryMaskDistanceTransform.execute(mask, budget: limit)
            }
        }
        #expect(throws: BinaryMaskDistanceRefusal.invalidBudget) {
            try BinaryMaskDistanceBudget(maximumVoxelCount: 0, maximumOutputBytes: 1,
                maximumWorkingBytes: 1, maximumPredicateCount: 1)
        }
    }

    @Test("squared-scale underflow and extent overflow refuse, including before scalar output allocation")
    func numericalLimits() throws {
        for scale in [1e-200, 1e154] {
            let mask = try fixture(.init(3, 1, 1), spacing: .init(scale, scale, scale)) { $0 > 0 }
            #expect(throws: BinaryMaskDistanceRefusal.unrepresentableDistance) {
                try BinaryMaskDistanceTransform.execute(mask, budget: budget())
            }
        }
    }

    @Test("source and frame identity stay bound while orientation preserves the local spacing metric")
    func geometryAndProvenance() throws {
        let first = try fixture(.init(5, 3, 2), source: 1) { $0 % 5 > 0 }
        let second = try fixture(.init(5, 3, 2), source: 2, reflected: true) { $0 % 5 > 0 }
        let a = try BinaryMaskDistanceTransform.execute(first, budget: budget())
        let b = try BinaryMaskDistanceTransform.execute(second, budget: budget())
        #expect(a.squaredDistances == b.squaredDistances && a.nearestBackgroundIndices == b.nearestBackgroundIndices)
        #expect(a.requestIdentity != b.requestIdentity && a.maskFieldIdentity != b.maskFieldIdentity)
        #expect(a.geometry == first.geometry && b.geometry == second.geometry)
        #expect(first.storage.count == second.storage.count)
        for index in 0..<first.storage.count {
            #expect(try first.storage.byte(at: index) == second.storage.byte(at: index))
        }
    }

    @Test("cancellation refuses and repeated executions preserve exact results and bounded work")
    @MainActor
    func cancellationAndRepeats() async throws {
        let mask = try fixture(.init(7, 5, 3)) { $0 % 7 > 0 }
        let first = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
        for _ in 0..<100 {
            let next = try BinaryMaskDistanceTransform.execute(mask, budget: budget())
            #expect(first.squaredDistances == next.squaredDistances)
            #expect(first.nearestBackgroundIndices == next.nearestBackgroundIndices)
            #expect(first.predicateCount == next.predicateCount)
        }
        let task = Task { try BinaryMaskDistanceTransform.execute(mask, budget: budget()) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func budget() throws -> BinaryMaskDistanceBudget {
        try .init(maximumVoxelCount: 1_000_000, maximumOutputBytes: 16_000_000,
            maximumWorkingBytes: 1_000_000, maximumPredicateCount: 100_000_000)
    }

    private func coordinate(_ index: Int, _ size: SIMD3<Int>) -> SIMD3<Int> {
        .init(index % size.x, (index / size.x) % size.y, index / (size.x * size.y))
    }

    private func fixture(_ size: SIMD3<Int>, spacing: SIMD3<Double> = .init(1, 1, 1), source: UInt8 = 1,
                         reflected: Bool = false, selected: (Int) -> Bool) throws -> BinaryVoxelMask {
        let dimensions = try VolumeDimensions(x: size.x, y: size.y, z: size.z)
        let geometry = try VoxelCenterGeometry(dimensions: dimensions, origin: .init(x: 32, y: -16, z: 8),
            xDirection: .init(x: reflected ? -1 : 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: spacing.x, y: spacing.y, z: spacing.z))
        var bits = [UInt8](repeating: 0, count: BinaryVoxelMask.packedByteCount(for: dimensions))
        for index in 0..<dimensions.voxelCount where selected(index) {
            bits[index / 8] |= UInt8(1) << (index % 8)
        }
        return try .init(packedBits: ImmutableByteStorage(adopting: bits,
            budget: .init(maximumBytes: bits.count)), geometry: geometry,
            sourceIdentity: .init(domain: .init("voxelia.validation.mask-distance"), canonicalPayload: [source]))
    }
}
