// SPDX-License-Identifier: MIT

import Testing
import VoxeliaSpatial

@MainActor
@Suite("Exact bounded polyline station counts")
struct PolylineStationCountTests {
    private func point(_ x: Double, _ y: Double, _ z: Double) throws -> FinitePoint3D {
        try .init(x: x, y: y, z: z)
    }

    @Test("explicit count differs from rounded reciprocal maximum-spacing intent")
    func reciprocalSpacing() throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(3, 0, 0), point(3, 4, 0)], maximumPointCount: 3)
        let exact = try path.stations(count: 56, maximumStationCount: 56)
        #expect(exact.count == 56 && exact.first?.point == path.points.first && exact.last?.point == path.points.last)
        // 7 / (7 / 55) rounds above 55 in binary64. The old API correctly
        // admits 57 stations to honor maximum spacing; it cannot mean 56 rows.
        #expect(try path.stations(maximumSpacing: 7.0 / 55, maximumStationCount: 57).count == 57)
        #expect(throws: SpatialPathRefusal.stationLimitExceeded) {
            try path.stations(maximumSpacing: 7.0 / 55, maximumStationCount: 56)
        }
        for (index, station) in exact.enumerated() {
            let arc = Double(index) * 7 / 55
            #expect(abs(station.distance - arc) < 2e-15)
            #expect(abs(station.point.x - min(arc, 3)) < 2e-15)
            #expect(abs(station.point.y - max(arc - 3, 0)) < 2e-15)
            #expect(station.point.z == 0)
        }
    }

    @Test("every requested count retains endpoints and original bent-path arc length")
    func countSweep() throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(3, 0, 0), point(3, 4, 0)], maximumPointCount: 3)
        for count in 2...1025 {
            let stations = try path.stations(count: count, maximumStationCount: 1025)
            #expect(stations.count == count)
            #expect(stations.first?.point == path.points.first && stations.last?.point == path.points.last)
            #expect(stations.first?.distance == 0 && stations.last?.distance == 7)
            for pair in zip(stations, stations.dropFirst()) { #expect(pair.0.distance < pair.1.distance) }
        }
        let coarse = try path.stations(count: 3, maximumStationCount: 3)
        #expect(coarse.map(\.distance) == [0, 3.5, 7])
        #expect(coarse[1].point == (try point(3, 0.5, 0)))
        #expect(try coarse[0].point.displacement(to: coarse[1].point).magnitude() < coarse[1].distance)
    }

    @Test("spacing and explicit-count plans share exact station and transport arithmetic")
    func sharedArithmetic() throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(1, 2, 0), point(3, 3, 1), point(4, 2, 3)],
            maximumPointCount: 4)
        let seed = try UnitVector3D(x: 0, y: 0, z: 1)
        for spacing in [0.125, 0.5, 1, 5, 100] {
            let previous = try PolylineFrameField3D(path: path, maximumSpacing: spacing,
                maximumStationCount: 100, initialNormal: seed)
            let counted = try PolylineFrameField3D(path: path, stationCount: previous.stations.count,
                maximumStationCount: 100, initialNormal: seed)
            #expect(counted == previous)
            let samples = try path.stations(count: counted.stations.count, maximumStationCount: 100)
            #expect(samples == (try path.stations(maximumSpacing: spacing, maximumStationCount: 100)))
        }
    }

    @Test("count admission and precision collapse refuse without coarsening or mutation")
    func refusal() throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(7, 0, 0)], maximumPointCount: 2)
        for count in [Int.min, -1, 0, 1] {
            #expect(throws: SpatialPathRefusal.invalidLimit) { try path.stations(count: count, maximumStationCount: 10) }
            #expect(throws: SpatialPathRefusal.invalidLimit) { try path.stations(count: 2, maximumStationCount: count) }
        }
        #expect(throws: SpatialPathRefusal.stationLimitExceeded) { try path.stations(count: 11, maximumStationCount: 10) }
        #expect(throws: SpatialPathRefusal.unrepresentableLength) {
            try path.stations(count: Int.max, maximumStationCount: Int.max)
        }
        let tiny = try Polyline3D(points: [point(0, 0, 0), point(.leastNonzeroMagnitude, 0, 0)], maximumPointCount: 2)
        #expect(try tiny.stations(count: 2, maximumStationCount: 3).map(\.point) == tiny.points)
        #expect(throws: SpatialPathRefusal.unrepresentableLength) { try tiny.stations(count: 3, maximumStationCount: 3) }
        #expect(path.length == 7 && path.points.count == 2)
        #expect(try path.stations(count: 11, maximumStationCount: 11).count == 11)
    }

    @Test("explicit-count frames retain analytic axes and original transport refusals")
    func frames() throws {
        for scale in [1e-200, 1.0, 1e150] {
            let path = try Polyline3D(points: [point(2 * scale, -3 * scale, 0),
                point(2 * scale, -3 * scale, 7 * scale)], maximumPointCount: 2)
            let field = try PolylineFrameField3D(path: path, stationCount: 56, maximumStationCount: 56,
                initialNormal: .init(x: 1, y: 0, z: 0))
            #expect(field.stations.count == 56)
            for (index, station) in field.stations.enumerated() {
                #expect(abs(station.distance / scale - Double(index) * 7 / 55) < 3e-15)
                #expect(station.frame.xAxis == (try .init(x: 1, y: 0, z: 0)))
                #expect(station.frame.yAxis == (try .init(x: 0, y: 1, z: 0)))
                #expect(station.frame.zAxis == (try .init(x: 0, y: 0, z: 1)))
            }
            #expect(throws: SpatialPathRefusal.ambiguousTransport) {
                try PolylineFrameField3D(path: path, stationCount: 56, maximumStationCount: 56,
                    initialNormal: .init(x: 0, y: 0, z: 1))
            }
        }
        let folded = try Polyline3D(points: [point(0, 0, 0), point(1, 0, 0), point(0, 0, 0)], maximumPointCount: 3)
        #expect(throws: SpatialPathRefusal.degenerateTangent) {
            try PolylineFrameField3D(path: folded, stationCount: 3, maximumStationCount: 3,
                initialNormal: .init(x: 0, y: 1, z: 0))
        }
    }

    @Test("expanded ceilings and repeated calls do not change geometry")
    func repeats() throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(3, 0, 0), point(3, 4, 0)], maximumPointCount: 3)
        let seed = try UnitVector3D(x: 0, y: 1, z: 0)
        let baseline = try PolylineFrameField3D(path: path, stationCount: 56, maximumStationCount: 56, initialNormal: seed)
        for _ in 0..<100 {
            #expect(try PolylineFrameField3D(path: path, stationCount: 56,
                maximumStationCount: 4096, initialNormal: seed) == baseline)
        }
    }

    @Test("pre-cancelled station and frame requests cannot publish")
    func cancellation() async throws {
        let path = try Polyline3D(points: [point(0, 0, 0), point(0, 0, 7)], maximumPointCount: 2)
        for frames in [false, true] {
            let pending = Task { @MainActor in
                if frames {
                    _ = try PolylineFrameField3D(path: path, stationCount: 56,
                        maximumStationCount: 56, initialNormal: .init(x: 1, y: 0, z: 0))
                } else { _ = try path.stations(count: 56, maximumStationCount: 56) }
            }
            pending.cancel()
            await #expect(throws: CancellationError.self) { try await pending.value }
        }
    }
}
