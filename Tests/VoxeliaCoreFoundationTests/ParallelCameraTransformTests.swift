// SPDX-License-Identifier: MIT
import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Generic parallel camera transforms")
struct ParallelCameraTransformTests {
    private func fixture(columns: Int = 5, rows: Int = 3) throws -> (ParallelRenderCamera, RenderViewport) {
        let viewport = try RenderViewport(columns: columns, rows: rows)
        let camera = try ParallelRenderCamera(nearPlaneCenter: .init(x: 0, y: 0, z: -4),
            farPlaneCenter: .init(x: 0, y: 0, z: 4), up: .init(x: 0, y: -1, z: 0),
            verticalExtent: 6, viewport: viewport)
        return (camera, viewport)
    }

    @Test("odd even and singleton rasters are centred on the supplied finite ray", arguments: [1, 2, 5, 8])
    func centres(count: Int) throws {
        let (camera, viewport) = try fixture(columns: count, rows: count)
        #expect(try camera.nearPlaneCenter(in: viewport) == .init(x: 0, y: 0, z: -4))
        #expect(try camera.farPlaneCenter(in: viewport) == .init(x: 0, y: 0, z: 4))
        #expect(camera.rowSpacing == 6 / Double(count) && camera.columnSpacing == camera.rowSpacing)
        #expect(camera.depth == 8)
    }

    @Test("raster translation and zoom preserve centre ray direction and depth")
    func translationAndScale() throws {
        let (camera, viewport) = try fixture()
        #expect(camera.nearPlaneOrigin == (try .init(x: -4, y: -2, z: -4)))
        let translated = try camera.translatedByRaster(columns: 2, rows: -3)
        #expect(try translated.nearPlaneCenter(in: viewport) == .init(x: 4, y: -6, z: -4))
        #expect(try translated.farPlaneCenter(in: viewport) == .init(x: 4, y: -6, z: 4))
        let scaled = try camera.replacingVerticalExtent(3, in: viewport)
        #expect(scaled.nearPlaneOrigin == (try .init(x: -2, y: -1, z: -4)))
        #expect(scaled.rowSpacing == 1 && scaled.depth == 8)
        #expect(try scaled.nearPlaneCenter(in: viewport) == camera.nearPlaneCenter(in: viewport))
    }

    @Test("scale preserves an explicitly anisotropic raster aspect")
    func anisotropicAspect() throws {
        let viewport = try RenderViewport(columns: 2, rows: 2)
        let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 0, y: 0, z: 0),
            columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 3, rowSpacing: 2, depth: 4)
        let scaled = try camera.replacingVerticalExtent(8, in: viewport)
        #expect(scaled.columnSpacing == 6 && scaled.rowSpacing == 4)
        #expect(scaled.nearPlaneOrigin == (try .init(x: -1.5, y: -1, z: 0)))
        #expect(try scaled.nearPlaneCenter(in: viewport) == camera.nearPlaneCenter(in: viewport))
    }

    @Test("quarter turns follow analytic ordered axes about the ray midpoint")
    func quarterTurns() throws {
        let (camera, viewport) = try fixture()
        let yaw = try camera.orbited(azimuthRadians: .pi / 2, elevationRadians: 0, in: viewport)
        let yawNear = try yaw.nearPlaneCenter(in: viewport)
        #expect(abs(yawNear.x - 4) < 1e-12 && abs(yawNear.y) < 1e-12 && abs(yawNear.z) < 1e-12)
        let both = try camera.orbited(azimuthRadians: .pi / 2, elevationRadians: .pi / 2, in: viewport)
        let near = try both.nearPlaneCenter(in: viewport)
        #expect(abs(near.x) < 1e-12 && abs(near.y - 4) < 1e-12 && abs(near.z) < 1e-12)
        #expect(abs(both.viewDirection.y + 1) < 1e-12 && abs(both.rowDirection.x + 1) < 1e-12)
        #expect(both.depth == camera.depth && both.rowSpacing == camera.rowSpacing)
    }

    @Test("repeated rotations preserve an orthonormal finite ray frame")
    func repeatedRotation() throws {
        let (initial, viewport) = try fixture()
        var camera = initial
        for _ in 0..<1000 {
            camera = try camera.orbited(azimuthRadians: 0.031, elevationRadians: -0.017, in: viewport)
        }
        let near = try camera.nearPlaneCenter(in: viewport)
        let far = try camera.farPlaneCenter(in: viewport)
        #expect(abs(near.x + far.x) < 1e-10 && abs(near.y + far.y) < 1e-10 && abs(near.z + far.z) < 1e-10)
        #expect(abs(try near.displacement(to: far).magnitude() - 8) < 1e-10)
        #expect(abs(try camera.columnDirection.vector.dot(camera.rowDirection.vector)) < 1e-12)
    }

    @Test("zero transformations retain exact existing camera identities")
    func unchangedIdentity() throws {
        let (camera, viewport) = try fixture()
        #expect(try camera.translatedByRaster(columns: 0, rows: 0) == camera)
        #expect(try camera.orbited(azimuthRadians: 0, elevationRadians: 0, in: viewport) == camera)
        #expect(try camera.replacingVerticalExtent(6, in: viewport) == camera)
    }

    @Test("nonfinite transforms and unrepresentable extents refuse")
    func refusals() throws {
        let (camera, viewport) = try fixture()
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try camera.orbited(azimuthRadians: .nan, elevationRadians: 0, in: viewport)
        }
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try camera.translatedByRaster(columns: .greatestFiniteMagnitude, rows: 0)
        }
        #expect(throws: RenderingContractError.nonPositiveCameraExtent) {
            try camera.replacingVerticalExtent(0, in: viewport)
        }
        #expect(throws: (any Error).self) {
            try ParallelRenderCamera(nearPlaneCenter: .init(x: 0, y: 0, z: 0),
                farPlaneCenter: .init(x: 0, y: 0, z: 1), up: .init(x: 0, y: 0, z: 1),
                verticalExtent: 6, viewport: viewport)
        }
    }
}
