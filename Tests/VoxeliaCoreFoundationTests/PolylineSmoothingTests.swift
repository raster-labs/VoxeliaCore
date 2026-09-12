// SPDX-License-Identifier: MIT

import Testing
import VoxeliaSpatial

@MainActor
@Suite("Bounded endpoint-preserving polyline smoothing")
struct PolylineSmoothingTests {
    private func point(_ x: Double, _ y: Double, _ z: Double = 0) throws -> FinitePoint3D {
        try .init(x: x, y: y, z: z)
    }

    @Test("analytic corner keeps authored points and endpoints but has its own arc length")
    func analyticCorner() throws {
        let authored = try Polyline3D(points: [point(0, 0), point(4, 0), point(4, 4)], maximumPointCount: 3)
        let first = try authored.smoothed(cornerCuttingPasses: 1, maximumPointCount: 6)
        let expected = try [point(0, 0), point(1, 0), point(3, 0), point(4, 1), point(4, 3), point(4, 4)]
        #expect(first.points == expected)
        #expect(abs(first.length - (6 + 2.0.squareRoot())) < 2e-15)
        let second = try authored.smoothed(cornerCuttingPasses: 2, maximumPointCount: 12)
        let secondExpected = try [point(0, 0), point(0.25, 0), point(0.75, 0), point(1.5, 0),
            point(2.5, 0), point(3.25, 0.25), point(3.75, 0.75), point(4, 1.5),
            point(4, 2.5), point(4, 3.25), point(4, 3.75), point(4, 4)]
        #expect(second.points == secondExpected)
        #expect(second.length < first.length)
        #expect(authored.length == 8 && authored.points.count == 3)
        #expect(try authored.smoothed(cornerCuttingPasses: 0, maximumPointCount: 3) == authored)
    }

    @Test("pass counts are exact with no silent ceiling or coarsening")
    func passCounts() throws {
        let path = try Polyline3D(points: [point(0, 0), point(16, 0)], maximumPointCount: 2)
        for passes in 0...8 {
            let count = 2 << passes
            let result = try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: count)
            #expect(result.points.count == count && result.length == 16)
            #expect(result.points.first == path.points.first && result.points.last == path.points.last)
            #expect(result.points.allSatisfy { $0.y == 0 && $0.z == 0 })
            #expect(try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: 4096) == result)
            if passes > 0 {
                #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
                    try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: count - 1)
                }
            }
        }
    }

    @Test("limits and integer overflow refuse before any pass")
    func limits() throws {
        let path = try Polyline3D(points: [point(0, 0), point(4, 0)], maximumPointCount: 2)
        for passes in [Int.min, -1] {
            #expect(throws: SpatialSmoothingRefusal.invalidPassCount) {
                try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: 16)
            }
        }
        for limit in [Int.min, -1, 0, 1] {
            #expect(throws: SpatialPathRefusal.invalidLimit) {
                try path.smoothed(cornerCuttingPasses: 0, maximumPointCount: limit)
            }
        }
        for passes in [1, 2, 4, Int.max] {
            #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
                try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: 3)
            }
        }
        #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
            try path.smoothed(cornerCuttingPasses: Int.max, maximumPointCount: Int.max)
        }
        let larger = try Polyline3D(points: [point(0, 0), point(4, 0), point(4, 4)], maximumPointCount: 3)
        #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
            try larger.smoothed(cornerCuttingPasses: 0, maximumPointCount: 2)
        }
    }

    @Test("precision collapse and retraced corner collisions refuse rather than deleting points")
    func precision() throws {
        for (left, right) in [(0.0, Double.leastNonzeroMagnitude), (1.0, 1.0.nextUp)] {
            let path = try Polyline3D(points: [point(left, 0), point(right, 0)], maximumPointCount: 2)
            #expect(throws: SpatialSmoothingRefusal.unrepresentableCorner) {
                try path.smoothed(cornerCuttingPasses: 1, maximumPointCount: 4)
            }
            // Two passes require eight points. A seven-point ceiling must
            // refuse before even the first pass reaches this collapsed edge.
            #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
                try path.smoothed(cornerCuttingPasses: 2, maximumPointCount: 7)
            }
            #expect(try path.smoothed(cornerCuttingPasses: 0, maximumPointCount: 2) == path)
        }
        let folded = try Polyline3D(points: [point(0, 0), point(4, 0), point(0, 0)], maximumPointCount: 3)
        #expect(throws: SpatialPathRefusal.degenerateSegment) {
            try folded.smoothed(cornerCuttingPasses: 1, maximumPointCount: 6)
        }
    }

    @Test("large shared origin and tiny and large scales preserve analytic geometry")
    func scales() throws {
        for scale in [1e-200, 1.0, 1e150] {
            let path = try Polyline3D(points: [point(0, 0), point(4 * scale, 0), point(4 * scale, 4 * scale)],
                maximumPointCount: 3)
            let result = try path.smoothed(cornerCuttingPasses: 1, maximumPointCount: 6)
            #expect(abs(result.length / scale - (6 + 2.0.squareRoot())) < 4e-15)
            #expect(result.points[1] == (try point(scale, 0)))
            #expect(result.points[3] == (try point(4 * scale, scale)))
        }
        let origin = 1e150
        let step = 16 * origin.ulp
        let path = try Polyline3D(points: [point(origin, origin), point(origin + step, origin)], maximumPointCount: 2)
        let result = try path.smoothed(cornerCuttingPasses: 1, maximumPointCount: 4)
        #expect(result.points[1].x - origin == step / 4)
        #expect(result.points[2].x - origin == 3 * step / 4)
        #expect(result.points.allSatisfy { $0.y == origin })
    }

    @Test("reflected translated and reversed paths preserve the same derived shape")
    func transformsAndRepeats() throws {
        let path = try Polyline3D(points: [point(0, 0, 1), point(4, 0, 2), point(4, 4, 3)], maximumPointCount: 3)
        let derived = try path.smoothed(cornerCuttingPasses: 4, maximumPointCount: 48)
        func transform(_ p: FinitePoint3D) throws -> FinitePoint3D { try point(16 - p.z, p.x + 8, p.y - 4) }
        let moved = try Polyline3D(points: path.points.map(transform), maximumPointCount: 3)
        #expect(try moved.smoothed(cornerCuttingPasses: 4, maximumPointCount: 48).points == derived.points.map(transform))
        let reversed = try Polyline3D(points: path.points.reversed(), maximumPointCount: 3)
        #expect(try reversed.smoothed(cornerCuttingPasses: 4, maximumPointCount: 48).points == Array(derived.points.reversed()))
        for _ in 0..<100 {
            #expect(try path.smoothed(cornerCuttingPasses: 4, maximumPointCount: 100) == derived)
        }
    }

    @Test("pre-cancelled requests cannot publish even an unchanged path")
    func cancellation() async throws {
        let path = try Polyline3D(points: [point(0, 0), point(4, 0)], maximumPointCount: 2)
        for passes in [0, 4] {
            let task = Task { @MainActor in try path.smoothed(cornerCuttingPasses: passes, maximumPointCount: 32) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }
}
