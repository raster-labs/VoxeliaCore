// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Shared spatial rotation")
struct SpatialRotationTests {
    // Captured against unchanged e9170901527a before extracting the camera kernel.
    // These binary64 tuples are regression references, not analytical oracles.
    @Test("camera orbit retains exact predecessor output after kernel extraction")
    func predecessorValues() throws {
        let viewport = try RenderViewport(columns: 4, rows: 6)
        let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 123.5, y: -65.25, z: 21.75),
            columnDirection: .init(x: 0.6, y: 0.8, z: 0), rowDirection: .init(x: -0.8, y: 0.6, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 2, rowSpacing: 3, depth: 17)
        let expected: [[UInt64]] = [
            [
                4638390956842811392, 13857664014349238272, 4626815298425585664, 4603579539098121011,
                4605380978949069210, 0, 13828753015803845018, 4603579539098121011,
                0, 0, 0, 4607182418800017408,
                4611686018427387904, 4613937818241073152, 4625478292286210048
            ],
            [
                4638259446639511117, 13857554709974509939, 4626367391438753371, 4603579539098121010,
                4605380978949069211, 0, 13828529006194245354, 4603411531890921260,
                4598081687320204666, 4596298953914270817, 13817888257363112775, 4606902406788017825,
                4611686018427387904, 4613937818241073152, 4625478292286210048
            ],
            [
                4638641756762395707, 13857773124722911427, 4628529532465290600, 4602917956143736009,
                4604498868343222541, 4602308182625945072, 13824056195130654880, 4604484306363998582,
                13826935311556871028, 13828354764344720920, 4593792352127534031, 4603958898840432037,
                4611686018427387904, 4613937818241073152, 4625478292286210048
            ],
            [
                4638371533702576079, 13857672838446121521, 4626807097386288262, 4603576942530527648,
                4605377516858944728, 13807962968880810169, 13828749127113586303, 4603582554836887325,
                4580554547685882428, 4584800419108189016, 4579565876882658603, 4607176790303739590,
                4611686018427387904, 4613937818241073152, 4625478292286210048
            ],
            [
                4638543967392513942, 13857778772261515184, 4627826249333259990, 4603579539098121009,
                4605380978949069211, 13604248574379425790, 13828184200319055254, 4603152927484528682,
                13824058793977931629, 13822655766536881641, 4597586184936835323, 4606471399444030200,
                4611686018427387904, 4613937818241073152, 4625478292286210048
            ],
        ]
        let angles = [(0.0, 0.0), (0.0, 0.25), (0.5, -0.75), (-0.031, 0.017), (6 * Double.pi, -0.4)]
        for (index, pair) in angles.enumerated() {
            let (yaw, pitch) = pair
            let result = try camera.orbited(azimuthRadians: yaw, elevationRadians: pitch, in: viewport)
            let values = [result.nearPlaneOrigin.x, result.nearPlaneOrigin.y, result.nearPlaneOrigin.z,
                result.columnDirection.x, result.columnDirection.y, result.columnDirection.z,
                result.rowDirection.x, result.rowDirection.y, result.rowDirection.z,
                result.viewDirection.x, result.viewDirection.y, result.viewDirection.z,
                result.columnSpacing, result.rowSpacing, result.depth]
            #expect(values.map(\.bitPattern) == expected[index])
        }
    }
}

extension SpatialRotationTests {
    @Test("cardinal rotations follow the right-hand rule and retain vector length")
    func cardinal() throws {
        let z = try UnitVector3D(x: 0, y: 0, z: 1)
        let vector = try FiniteVector3D(x: 2, y: 0, z: 3)
        let positive = try vector.rotated(around: z, angleRadians: .pi / 2)
        let negative = try vector.rotated(around: z, angleRadians: -.pi / 2)
        #expect(abs(positive.x) < 1e-12 && abs(positive.y - 2) < 1e-12 && abs(positive.z - 3) < 1e-12)
        #expect(abs(negative.x) < 1e-12 && abs(negative.y + 2) < 1e-12 && abs(negative.z - 3) < 1e-12)
        #expect(abs(try positive.magnitude() - vector.magnitude()) < 1e-12)
        #expect(try vector.rotated(around: z, angleRadians: 0) == vector)
    }

    @Test("arbitrary-axis rotations agree with an independent quaternion matrix")
    func quaternionReference() throws {
        for index in 1...80 {
            let axis = try FiniteVector3D(x: Double(index % 7 - 3), y: Double(index % 11 - 5), z: 2).normalized()
            let vector = try FiniteVector3D(x: Double(index % 13 - 6), y: Double(index % 17 - 8), z: -3)
            let angle = Double(index - 40) * 0.173
            let expected = try quaternionRotation(vector, axis: axis, angle: angle)
            let actual = try vector.rotated(around: axis, angleRadians: angle)
            #expect(abs(actual.x - expected.x) < 1e-11)
            #expect(abs(actual.y - expected.y) < 1e-11)
            #expect(abs(actual.z - expected.z) < 1e-11)
            let restored = try actual.rotated(around: axis, angleRadians: -angle)
            #expect(abs(restored.x - vector.x) < 1e-11)
            #expect(abs(restored.y - vector.y) < 1e-11)
            #expect(abs(restored.z - vector.z) < 1e-11)
        }
    }

    @Test("frame orientation rotates around fixed origin and preserves either handedness")
    func frames() throws {
        let origin = try FinitePoint3D(x: 123.25, y: -87.5, z: 91)
        let axis = try FiniteVector3D(x: 1, y: 2, z: 3).normalized()
        for reflected in [false, true] {
            let frame = try CartesianFrame3D(origin: origin, xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: reflected ? -1 : 1))
            let result = try frame.rotatingAxes(around: axis, angleRadians: 0.713)
            #expect(result.origin == origin && result.handedness == frame.handedness)
            #expect(abs(try result.xAxis.vector.dot(result.yAxis.vector)) < 1e-12)
            #expect(abs(try result.xAxis.vector.dot(result.zAxis.vector)) < 1e-12)
            #expect(abs(try result.yAxis.vector.dot(result.zAxis.vector)) < 1e-12)
            #expect(try frame.rotatingAxes(around: axis, angleRadians: 0) == frame)
            for _ in 0..<100 {
                #expect(try frame.rotatingAxes(around: axis, angleRadians: 0.713) == result)
            }
            var repeated = frame
            for _ in 0..<1000 { repeated = try repeated.rotatingAxes(around: axis, angleRadians: 0.031) }
            #expect(repeated.origin == origin && repeated.handedness == frame.handedness)
            #expect(abs(try repeated.xAxis.vector.dot(repeated.yAxis.vector)) < 1e-12)
        }
    }

    @Test("nonfinite angles and unrepresentable rotated vectors refuse without clamping")
    func refusals() throws {
        let axis = try UnitVector3D(x: 0, y: 0, z: 1)
        let vector = try FiniteVector3D(x: 2, y: 3, z: 4)
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: axis)
        for angle in [Double.nan, .infinity, -.infinity] {
            #expect(throws: SpatialContractError.nonFiniteValue(field: .transformedDirection)) {
                try vector.rotated(around: axis, angleRadians: angle)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .transformedDirection)) {
                try frame.rotatingAxes(around: axis, angleRadians: angle)
            }
        }
        let extreme = try FiniteVector3D(x: .greatestFiniteMagnitude, y: .greatestFiniteMagnitude, z: 0)
        #expect(try extreme.rotated(around: axis, angleRadians: 0) == extreme)
        #expect(throws: SpatialContractError.nonFiniteValue(field: .vectorY)) {
            try extreme.rotated(around: axis, angleRadians: .pi / 4)
        }
    }

    // Independent reference: construct a unit quaternion and expand its 3x3
    // rotation matrix. This does not use the production cross/dot kernel.
    private func quaternionRotation(_ v: FiniteVector3D, axis: UnitVector3D, angle: Double) throws -> FiniteVector3D {
        let w = cos(angle / 2)
        let x = axis.x * sin(angle / 2), y = axis.y * sin(angle / 2), z = axis.z * sin(angle / 2)
        return try .init(
            x: (w * w + x * x - y * y - z * z) * v.x + 2 * (x * y - w * z) * v.y + 2 * (x * z + w * y) * v.z,
            y: 2 * (x * y + w * z) * v.x + (w * w - x * x + y * y - z * z) * v.y + 2 * (y * z - w * x) * v.z,
            z: 2 * (x * z - w * y) * v.x + 2 * (y * z + w * x) * v.y + (w * w - x * x - y * y + z * z) * v.z)
    }
}
