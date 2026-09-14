// SPDX-License-Identifier: MIT
import Testing
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Complete voxel support camera fitting")
struct ParallelVolumeCameraFramingTests {
    private func fixture(reflected: Bool = false, singleton: Bool = false) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(dimensions: .init(x: singleton ? 1 : 3, y: singleton ? 1 : 2, z: singleton ? 1 : 4),
            origin: .init(x: 10, y: 20, z: 30), xDirection: .init(x: reflected ? -1 : 1, y: 0, z: 0),
            yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 2, y: 3, z: 5))
    }

    @Test("anisotropic full cells, padding and aspect have analytic extents")
    func aligned() throws {
        let geometry = try fixture()
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0.25)
        let viewport = try RenderViewport(columns: 8, rows: 4)
        let camera = try framing.camera(columnDirection: geometry.frame.xAxis,
            viewDirection: geometry.frame.zAxis, viewport: viewport)
        expectPoint(try camera.nearPlaneCenter(in: viewport), 12, 21.5, 22.5)
        expectPoint(try camera.farPlaneCenter(in: viewport), 12, 21.5, 52.5)
        #expect(camera.depth == 30 && camera.rowSpacing == 2.25 && camera.columnSpacing == 2.25)
        #expect(abs(framing.maximumDepth - 472.0.squareRoot() * 1.5) < 1e-12)
    }

    @Test("singleton cells retain physical extent and narrow rasters fit width")
    func singletonAndAspect() throws {
        let geometry = try fixture(singleton: true)
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0)
        let viewport = try RenderViewport(columns: 1, rows: 4)
        let camera = try framing.camera(columnDirection: geometry.frame.xAxis,
            viewDirection: geometry.frame.zAxis, viewport: viewport)
        expectPoint(try camera.nearPlaneCenter(in: viewport), 10, 20, 27.5)
        #expect(camera.depth == 5 && camera.columnSpacing == 2 && camera.rowSpacing == 2)
    }

    @Test("reflected sources produce right-handed cameras without changing world support")
    func reflected() throws {
        let geometry = try fixture(reflected: true)
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0)
        let viewport = try RenderViewport(columns: 3, rows: 3)
        let camera = try framing.camera(columnDirection: geometry.frame.xAxis,
            viewDirection: geometry.frame.yAxis, viewport: viewport)
        expectPoint(try camera.nearPlaneCenter(in: viewport), 8, 18.5, 37.5)
        #expect(camera.rowDirection.z == 1 && camera.depth == 6)
        #expect(try camera.columnDirection.vector.cross(camera.rowDirection.vector) == camera.viewDirection.vector)
    }

    @Test("oblique fit encloses independent corner projections within the pixel cell edges")
    func oblique() throws {
        let geometry = try fixture()
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0)
        let viewport = try RenderViewport(columns: 7, rows: 4)
        let s = 0.5.squareRoot()
        let camera = try framing.camera(columnDirection: .init(x: s, y: s, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), viewport: viewport)
        #expect(abs(camera.rowSpacing * 4 - 12 * s) < 1e-12)
        try expectCorners(geometry, camera, viewport, lateral: true)
    }

    @Test("orbit depth refit encloses all source corners and preserves panned raster axes and scale")
    func orbitAndPan() throws {
        let geometry = try fixture()
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0.1)
        let viewport = try RenderViewport(columns: 9, rows: 5)
        var camera = try framing.camera(columnDirection: geometry.frame.xAxis,
            viewDirection: geometry.frame.zAxis, viewport: viewport)
        for _ in 0..<100 {
            let moved = try camera.orbited(azimuthRadians: 0.17, elevationRadians: -0.11, in: viewport)
                .translatedByRaster(columns: 0.3, rows: -0.2)
            camera = try framing.refittingDepth(of: moved)
            let delta = try moved.nearPlaneOrigin.displacement(to: camera.nearPlaneOrigin)
            #expect(abs(try delta.dot(moved.columnDirection.vector)) < 1e-10)
            #expect(abs(try delta.dot(moved.rowDirection.vector)) < 1e-10)
            #expect(camera.rowSpacing == moved.rowSpacing && camera.columnSpacing == moved.columnSpacing)
            #expect(camera.viewDirection == moved.viewDirection && camera.rowDirection == moved.rowDirection)
            #expect(camera.depth <= framing.maximumDepth + 1e-10)
            try expectCorners(geometry, camera, viewport, lateral: false)
        }
    }

    @Test("invalid padding, nonorthogonal axes and overflowing padding refuse")
    func refusals() throws {
        let geometry = try fixture()
        for padding in [-1.0, .infinity, .nan] {
            #expect(throws: RenderingContractError.nonPositiveCameraExtent) {
                try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: padding)
            }
        }
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: .greatestFiniteMagnitude)
        }
        let framing = try ParallelVolumeCameraFraming(geometry: geometry, paddingFraction: 0)
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try framing.camera(columnDirection: geometry.frame.xAxis, viewDirection: geometry.frame.xAxis,
                viewport: .init(columns: 1, rows: 1))
        }
    }

    private func expectPoint(_ point: FinitePoint3D, _ x: Double, _ y: Double, _ z: Double) {
        #expect(abs(point.x - x) < 1e-12 && abs(point.y - y) < 1e-12 && abs(point.z - z) < 1e-12)
    }

    private func expectCorners(_ geometry: VoxelCenterGeometry, _ camera: ParallelRenderCamera,
                               _ viewport: RenderViewport, lateral: Bool) throws {
        for x in [-0.5, Double(geometry.dimensions.x) - 0.5] {
            for y in [-0.5, Double(geometry.dimensions.y) - 0.5] {
                for z in [-0.5, Double(geometry.dimensions.z) - 0.5] {
                    let world = try geometry.indexToWorld.transform(FinitePoint3D(x: x, y: y, z: z))
                    let offset = try camera.nearPlaneOrigin.displacement(to: world)
                    let depth = try offset.dot(camera.viewDirection.vector)
                    #expect(depth >= -1e-10 && depth <= camera.depth + 1e-10)
                    if lateral {
                        let column = try offset.dot(camera.columnDirection.vector) / camera.columnSpacing
                        let row = try offset.dot(camera.rowDirection.vector) / camera.rowSpacing
                        #expect(column >= -0.5 - 1e-10 && column <= Double(viewport.columns) - 0.5 + 1e-10)
                        #expect(row >= -0.5 - 1e-10 && row <= Double(viewport.rows) - 0.5 + 1e-10)
                    }
                }
            }
        }
    }
}
