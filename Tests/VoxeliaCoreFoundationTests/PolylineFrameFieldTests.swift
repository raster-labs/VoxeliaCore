// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaSpatial

@MainActor
@Suite("Bounded generic polyline stations and transported frames")
struct PolylineFrameFieldTests {
    private func point(_ x: Double, _ y: Double, _ z: Double) throws -> FinitePoint3D {
        try .init(x: x, y: y, z: z)
    }

    @Test("stations preserve exact endpoints and original arc distance across a corner")
    func arcStations() throws {
        let input = try [point(0, 0, 0), point(3, 0, 0), point(3, 4, 0)]
        let path = try Polyline3D(points: input, maximumPointCount: 3)
        #expect(path.cumulativeLengths == [0, 3, 7])
        let stations = try path.stations(maximumSpacing: 1, maximumStationCount: 8)
        for (index, station) in stations.enumerated() {
            #expect(station.distance == Double(index))
            #expect(station.point == (try point(Double(min(index, 3)), Double(max(0, index - 3)), 0)))
        }
        let coarse = try path.stations(maximumSpacing: 2, maximumStationCount: 5)
        #expect(coarse.map(\.distance) == [0, 1.75, 3.5, 5.25, 7])
        #expect(coarse.first?.point == input.first && coarse.last?.point == input.last)
        let reverse = try Polyline3D(points: input.reversed(), maximumPointCount: 3)
            .stations(maximumSpacing: 1, maximumStationCount: 8)
        #expect(reverse.map(\.point) == stations.reversed().map(\.point))
        #expect(try path.stations(maximumSpacing: 100, maximumStationCount: 2).map(\.point) == [input[0], input[2]])
    }

    @Test("bounds and nonfinite arithmetic refuse without changing path or coarsening")
    func boundedAdmission() throws {
        let input = try [point(0, 0, 0), point(10, 0, 0)]
        let path = try Polyline3D(points: input, maximumPointCount: 2)
        #expect(throws: SpatialPathRefusal.pointLimitExceeded) {
            try Polyline3D(points: input + [point(20, 0, 0)], maximumPointCount: 2)
        }
        #expect(throws: SpatialPathRefusal.insufficientPoints) {
            try Polyline3D(points: [input[0]], maximumPointCount: 2)
        }
        #expect(throws: SpatialPathRefusal.degenerateSegment) {
            try Polyline3D(points: [input[0], input[0]], maximumPointCount: 2)
        }
        #expect(throws: SpatialPathRefusal.invalidLimit) {
            try Polyline3D(points: input, maximumPointCount: -1)
        }
        for limit in [-1, 0, 1] {
            #expect(throws: SpatialPathRefusal.invalidLimit) {
                try path.stations(maximumSpacing: 1, maximumStationCount: limit)
            }
        }
        for spacing in [Double.nan, .infinity, 0, -1] {
            #expect(throws: SpatialPathRefusal.invalidSpacing) {
                try path.stations(maximumSpacing: spacing, maximumStationCount: 100)
            }
        }
        for (spacing, count) in [(1.0, 10), (Double.leastNonzeroMagnitude, Int.max)] {
            #expect(throws: SpatialPathRefusal.stationLimitExceeded) {
                try path.stations(maximumSpacing: spacing, maximumStationCount: count)
            }
        }
        #expect(throws: SpatialPathRefusal.unrepresentableLength) {
            try path.stations(maximumSpacing: path.length.ulp / 2, maximumStationCount: Int.max)
        }
        #expect(path.points == input && path.length == 10)
        #expect(try path.stations(maximumSpacing: 1, maximumStationCount: 11).count == 11)
        #expect(throws: SpatialPathRefusal.unrepresentableLength) {
            try Polyline3D(points: [point(0, 0, 0), point(1e300, 0, 0), point(1e300, 1, 0)], maximumPointCount: 3)
        }
        #expect(throws: SpatialContractError.self) {
            try Polyline3D(points: [point(-1e308, 0, 0), point(1e308, 0, 0)], maximumPointCount: 2)
        }
    }

    @Test("straight stations have analytic frames and scale independent geometry")
    func straightFrames() throws {
        for scale in [1e-200, 1.0, 1e150] {
            let path = try Polyline3D(points: [point(2 * scale, 3 * scale, 0),
                point(2 * scale, 3 * scale, 8 * scale)], maximumPointCount: 2)
            let field = try PolylineFrameField3D(path: path, maximumSpacing: 2 * scale,
                maximumStationCount: 8, initialNormal: .init(x: 1, y: 0, z: 0))
            #expect(field.stations.count == 5)
            for (index, station) in field.stations.enumerated() {
                #expect(abs(station.distance / scale - Double(index) * 2) < 1e-12)
                #expect(station.frame.xAxis == (try .init(x: 1, y: 0, z: 0)))
                #expect(station.frame.yAxis == (try .init(x: 0, y: 1, z: 0)))
                #expect(station.frame.zAxis == (try .init(x: 0, y: 0, z: 1)))
                #expect(station.frame.handedness == .rightHanded)
            }
        }
    }

    @Test("planar bends have a constant binormal and no added twist")
    func planarFrames() throws {
        let path = try Polyline3D(points: [point(-1, 0, 0), point(0, 0, 0), point(0, 1, 0)], maximumPointCount: 3)
        let field = try PolylineFrameField3D(path: path, maximumSpacing: 1,
            maximumStationCount: 3, initialNormal: .init(x: 0, y: 1, z: 0))
        let tangents = [(1.0, 0.0), (sqrt(0.5), sqrt(0.5)), (0.0, 1.0)]
        for (station, tangent) in zip(field.stations, tangents) {
            #expect(abs(station.frame.zAxis.x - tangent.0) < 1e-12)
            #expect(abs(station.frame.zAxis.y - tangent.1) < 1e-12)
            #expect(abs(station.frame.xAxis.x + tangent.1) < 1e-12)
            #expect(abs(station.frame.xAxis.y - tangent.0) < 1e-12)
            #expect(station.frame.yAxis == (try .init(x: 0, y: 0, z: 1)))
        }
    }

    @Test("transport is equivariant under translated rotations and reflections")
    func transformedFrames() throws {
        let points = try [point(0, 0, 0), point(1, 2, 0), point(3, 3, 1), point(4, 2, 3)]
        let path = try Polyline3D(points: points, maximumPointCount: 4)
        let initial = try UnitVector3D(x: 0, y: 0, z: 1)
        let baseline = try PolylineFrameField3D(path: path, maximumSpacing: 0.25,
            maximumStationCount: 100, initialNormal: initial)
        for reflection in [-1.0, 1.0] {
            func transform(_ vector: UnitVector3D) throws -> UnitVector3D {
                try .init(x: -reflection * vector.y, y: vector.z, z: -vector.x)
            }
            let transformed = try Polyline3D(points: points.map {
                try point(8 - reflection * $0.y, -4 + $0.z, 16 - $0.x)
            }, maximumPointCount: 4)
            let field = try PolylineFrameField3D(path: transformed, maximumSpacing: 0.25,
                maximumStationCount: 100, initialNormal: transform(initial))
            #expect(field.stations.count == baseline.stations.count)
            for (actual, original) in zip(field.stations, baseline.stations) {
                #expect(abs(actual.distance - original.distance) < 1e-12)
                for (observed, expected) in [(actual.frame.xAxis, try transform(original.frame.xAxis)),
                    (actual.frame.zAxis, try transform(original.frame.zAxis))] {
                    #expect(try observed.vector.cross(expected.vector).magnitude() < 1e-11)
                    #expect(try observed.vector.dot(expected.vector) > 0.99999999999)
                }
                let binormal = try transform(original.frame.yAxis).vector.scaled(by: reflection)
                #expect(try actual.frame.yAxis.vector.dot(binormal) > 0.99999999999)
                #expect(actual.frame.handedness == .rightHanded)
            }
        }
    }

    @Test("parallel seed, degenerate tangent and exact reversal remain explicit refusals")
    func ambiguousFrames() throws {
        let seed = try UnitVector3D(x: 0, y: 1, z: 0)
        let line = try Polyline3D(points: [point(0, 0, 0), point(2, 0, 0)], maximumPointCount: 2)
        #expect(throws: SpatialPathRefusal.ambiguousTransport) {
            try PolylineFrameField3D(path: line, maximumSpacing: 1, maximumStationCount: 3,
                initialNormal: .init(x: 1, y: 0, z: 0))
        }
        let folded = try Polyline3D(points: [point(0, 0, 0), point(1, 0, 0), point(0, 0, 0)], maximumPointCount: 3)
        #expect(throws: SpatialPathRefusal.degenerateTangent) {
            try PolylineFrameField3D(path: folded, maximumSpacing: 1, maximumStationCount: 3, initialNormal: seed)
        }
        let reversal = try Polyline3D(points: [point(0, 0, 0), point(1.25, 0, 0), point(-1.5, 0, 0)], maximumPointCount: 3)
        #expect(throws: SpatialPathRefusal.ambiguousTransport) {
            try PolylineFrameField3D(path: reversal, maximumSpacing: 1, maximumStationCount: 5, initialNormal: seed)
        }
    }

    @Test("one hundred frame rebuilds reproduce the exact path without accumulated rotation")
    func deterministicFrames() throws {
        let path = try Polyline3D(points: (0..<50).map { index in
            let t = Double(index) / 10
            return try point(cos(t), sin(t), t / 2)
        }, maximumPointCount: 50)
        let seed = try UnitVector3D(x: 0, y: 0, z: 1)
        let reference = try PolylineFrameField3D(path: path, maximumSpacing: 0.05,
            maximumStationCount: 200, initialNormal: seed)
        for _ in 0..<100 {
            #expect(try PolylineFrameField3D(path: path, maximumSpacing: 0.05,
                maximumStationCount: 200, initialNormal: seed) == reference)
        }
        let expandedBudget = try PolylineFrameField3D(path: path, maximumSpacing: 0.05,
            maximumStationCount: 1000, initialNormal: seed)
        #expect(expandedBudget == reference)
        #expect(reference.stations.first?.frame.origin == path.points.first)
        #expect(reference.stations.last?.frame.origin == path.points.last)
    }

    @Test("cancelled requests cannot publish paths, stations or frame fields")
    func cancellation() async throws {
        let points = try [point(0, 0, 0), point(0, 0, 10)]
        let path = try Polyline3D(points: points, maximumPointCount: 2)
        for operation in 0..<3 {
            let task = Task { @MainActor in
                if operation == 0 { _ = try Polyline3D(points: points, maximumPointCount: 2) }
                if operation == 1 { _ = try path.stations(maximumSpacing: 1, maximumStationCount: 11) }
                if operation == 2 {
                    _ = try PolylineFrameField3D(path: path, maximumSpacing: 1,
                        maximumStationCount: 11, initialNormal: .init(x: 1, y: 0, z: 0))
                }
            }
            task.cancel()
            do { try await task.value; Issue.record("Cancelled path operation published a result") }
            catch { #expect(error is CancellationError) }
        }
    }
}
