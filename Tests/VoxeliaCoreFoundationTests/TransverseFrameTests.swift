// SPDX-License-Identifier: MIT

import Testing
import VoxeliaSpatial

@Suite("Explicit transverse reference frames")
struct TransverseFrameTests {
    @Test("cardinal and oblique frames retain origin and tangent with analytic handedness")
    func analyticFrames() throws {
        let origin = try FinitePoint3D(x: 100, y: -20, z: 3)
        for sign in [-1.0, 1.0] {
            let tangent = try UnitVector3D(x: sign * 0.6, y: 0.8, z: 0)
            let frame = try CartesianFrame3D(origin: origin, tangent: tangent,
                transverseReference: .init(x: 0, y: 0, z: 1))
            #expect(frame.origin == origin && frame.zAxis == tangent)
            #expect(frame.xAxis == (try .init(x: 0, y: 0, z: 1)))
            #expect(abs(frame.yAxis.x - 0.8) < 1e-14)
            #expect(abs(frame.yAxis.y + sign * 0.6) < 1e-14)
            #expect(frame.handedness == .rightHanded)
        }
    }

    @Test("along-tangent components do not change the selected transverse direction")
    func directionProjection() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let tangent = try UnitVector3D(x: 0, y: 0, z: 1)
        for along in [-100.0, -1, 0, 1, 100] {
            let reference = try FiniteVector3D(x: 3, y: 4, z: along).normalized()
            let frame = try CartesianFrame3D(origin: origin, tangent: tangent, transverseReference: reference)
            #expect(abs(frame.xAxis.x - 0.6) < 1e-14 && abs(frame.xAxis.y - 0.8) < 1e-14)
            #expect(abs(frame.yAxis.x + 0.8) < 1e-14 && abs(frame.yAxis.y - 0.6) < 1e-14)
            #expect(frame.xAxis.z == 0 && frame.yAxis.z == 0)
        }
    }

    @Test("fully oblique projection agrees with independent determinant reference")
    func determinantReference() throws {
        let tangent = try FiniteVector3D(x: 2, y: -3, z: 6).normalized()
        let reference = try FiniteVector3D(x: 4, y: 5, z: -1).normalized()
        // Integer cross products: tangent x reference = (-27,26,22),
        // then binormal x tangent = (222,206,29).
        let xLength = (222.0 * 222 + 206 * 206 + 29 * 29).squareRoot()
        let yLength = (27.0 * 27 + 26 * 26 + 22 * 22).squareRoot()
        let frame = try CartesianFrame3D(origin: .init(x: -3, y: 5, z: 7), tangent: tangent,
            transverseReference: reference)
        for (actual, expected) in [(frame.xAxis.x, 222 / xLength), (frame.xAxis.y, 206 / xLength),
            (frame.xAxis.z, 29 / xLength), (frame.yAxis.x, -27 / yLength),
            (frame.yAxis.y, 26 / yLength), (frame.yAxis.z, 22 / yLength)] {
            #expect(abs(actual - expected) < 1e-14)
        }
    }

    @Test("undefined seeds refuse while a representable small transverse component remains explicit")
    func undefinedReference() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let tangent = try UnitVector3D(x: 0, y: 0, z: 1)
        for sign in [-1.0, 1.0] {
            #expect(throws: SpatialPathRefusal.ambiguousTransport) {
                try CartesianFrame3D(origin: origin, tangent: tangent,
                    transverseReference: .init(x: 0, y: 0, z: sign))
            }
        }
        let frame = try CartesianFrame3D(origin: origin, tangent: tangent,
            transverseReference: FiniteVector3D(x: 1e-12, y: 0, z: 1).normalized())
        #expect(frame.xAxis == (try .init(x: 1, y: 0, z: 0)))
    }

    @Test("one hundred repeated explicit frames equal the transported initial frame")
    func sharedProjectionAndRepeats() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let tangent = try UnitVector3D(x: 0.6, y: 0.8, z: 0)
        let reference = try FiniteVector3D(x: 2, y: 3, z: 4).normalized()
        let expected = try CartesianFrame3D(origin: origin, tangent: tangent, transverseReference: reference)
        let path = try Polyline3D(points: [origin, .init(x: 3, y: 4, z: 0)], maximumPointCount: 2)
        let transported = try PolylineFrameField3D(path: path, maximumSpacing: 5,
            maximumStationCount: 2, initialNormal: reference)
        #expect(transported.stations[0].frame == expected)
        for _ in 0..<100 {
            #expect(try CartesianFrame3D(origin: origin, tangent: tangent, transverseReference: reference) == expected)
        }
    }

    @Test("oblique exactly parallel seeds refuse despite a rounded nonunit dot product")
    func obliqueParallelReference() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let tangent = try FiniteVector3D(x: 2, y: -3, z: 6).normalized()
        for reference in [tangent, try tangent.vector.scaled(by: -1).normalized()] {
            #expect(throws: SpatialPathRefusal.ambiguousTransport) {
                try CartesianFrame3D(origin: origin, tangent: tangent, transverseReference: reference)
            }
        }
    }

    @Test("path seeds share the same oblique parallel refusal")
    func obliqueParallelPathSeed() throws {
        let path = try Polyline3D(points: [.init(x: 0, y: 0, z: 0), .init(x: 2, y: -3, z: 6)],
            maximumPointCount: 2)
        let seed = try FiniteVector3D(x: 2, y: -3, z: 6).normalized()
        #expect(throws: SpatialPathRefusal.ambiguousTransport) {
            try PolylineFrameField3D(path: path, maximumSpacing: 7, maximumStationCount: 2,
                initialNormal: seed)
        }
    }
}
