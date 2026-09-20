// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Simultaneous parallel camera rotation")
struct ParallelCameraTumbleTests {
    private func fixture(columns: Int = 8, rows: Int = 5) throws -> (ParallelRenderCamera, RenderViewport) {
        let viewport = try RenderViewport(columns: columns, rows: rows)
        let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 3, y: -7, z: 11),
            columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 3, rowSpacing: 2, depth: 12)
        return (camera, viewport)
    }

    private func close(_ lhs: FinitePoint3D, _ rhs: FinitePoint3D, tolerance: Double = 1e-10) {
        #expect(abs(lhs.x - rhs.x) < tolerance && abs(lhs.y - rhs.y) < tolerance
            && abs(lhs.z - rhs.z) < tolerance)
    }

    @Test("diagonal quarter turn has an independent analytic pose, not ordered yaw/pitch")
    func diagonal() throws {
        let (camera, viewport) = try fixture()
        let component = Double.pi / (2 * sqrt(2.0))
        let result = try camera.tumbled(azimuthRadians: component, elevationRadians: component, in: viewport)
        let rootHalf = sqrt(0.5)
        #expect(abs(result.viewDirection.x + rootHalf) < 1e-12)
        #expect(abs(result.viewDirection.y + rootHalf) < 1e-12 && abs(result.viewDirection.z) < 1e-12)
        #expect(abs(result.columnDirection.x - 0.5) < 1e-12)
        #expect(abs(result.columnDirection.y + 0.5) < 1e-12)
        #expect(abs(result.columnDirection.z - rootHalf) < 1e-12)
        close(try result.nearPlaneCenter(in: viewport),
            try .init(x: 13.5 + 6 * rootHalf, y: -3 + 6 * rootHalf, z: 17))
        #expect(result.columnSpacing == 3 && result.rowSpacing == 2 && result.depth == 12)
        let ordered = try camera.orbited(azimuthRadians: component, elevationRadians: component, in: viewport)
        #expect(abs(ordered.viewDirection.z - result.viewDirection.z) > 0.1)
    }

    @Test("subdividing a straight rotation vector preserves pose and reversal", arguments: [1, 2, 17, 120])
    func subdivision(count: Int) throws {
        let (camera, viewport) = try fixture()
        let direct = try camera.tumbled(azimuthRadians: 0.8, elevationRadians: -0.6, in: viewport)
        var divided = camera
        for _ in 0..<count {
            divided = try divided.tumbled(azimuthRadians: 0.8 / Double(count),
                elevationRadians: -0.6 / Double(count), in: viewport)
        }
        close(divided.nearPlaneOrigin, direct.nearPlaneOrigin)
        close(try divided.farPlaneCenter(in: viewport), try direct.farPlaneCenter(in: viewport))
        let reversed = try divided.tumbled(azimuthRadians: -0.8, elevationRadians: 0.6, in: viewport)
        close(reversed.nearPlaneOrigin, camera.nearPlaneOrigin)
        #expect(abs(reversed.columnDirection.x - 1) < 1e-12 && abs(reversed.rowDirection.y - 1) < 1e-12)
    }

    @Test("odd even singleton and long sequences preserve midpoint, aspect and handedness", arguments: [1, 2, 7])
    func invariants(count: Int) throws {
        let (initial, viewport) = try fixture(columns: count, rows: count)
        let midpoint = try initial.nearPlaneCenter(in: viewport)
            .adding(initial.viewDirection.vector.scaled(by: initial.depth / 2))
        var camera = initial
        for _ in 0..<1000 {
            camera = try camera.tumbled(azimuthRadians: 0.031, elevationRadians: -0.017, in: viewport)
        }
        close(try camera.nearPlaneCenter(in: viewport)
            .adding(camera.viewDirection.vector.scaled(by: camera.depth / 2)), midpoint)
        #expect(camera.columnSpacing == 3 && camera.rowSpacing == 2 && camera.depth == 12)
        #expect(abs(try camera.columnDirection.vector.dot(camera.rowDirection.vector)) < 1e-12)
        let handedness = try camera.columnDirection.vector.cross(camera.rowDirection.vector)
            .dot(camera.viewDirection.vector)
        #expect(abs(handedness - 1) < 1e-12)
    }

    @Test("zero is exact, invalid angles refuse and inputs are not clamped")
    func bounds() throws {
        let (camera, viewport) = try fixture()
        #expect(try camera.tumbled(azimuthRadians: 0, elevationRadians: -0.0, in: viewport) == camera)
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
                try camera.tumbled(azimuthRadians: value, elevationRadians: 0, in: viewport)
            }
            #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
                try camera.tumbled(azimuthRadians: 0, elevationRadians: value, in: viewport)
            }
        }
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try camera.tumbled(azimuthRadians: .greatestFiniteMagnitude,
                elevationRadians: .greatestFiniteMagnitude, in: viewport)
        }
        let turn = try camera.tumbled(azimuthRadians: 2 * .pi, elevationRadians: 0, in: viewport)
        close(turn.nearPlaneOrigin, camera.nearPlaneOrigin)
    }
}
