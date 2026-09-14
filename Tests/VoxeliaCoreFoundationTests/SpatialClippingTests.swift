// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Generic geometric volume clipping")
struct SpatialClippingTests {
    @Test("half spaces have explicit side, closed boundary and common-unit tolerance")
    func halfSpace() throws {
        let plane = try HalfSpace3D(point: .init(x: 10, y: 20, z: 30),
            normal: .init(x: 1, y: 0, z: 0), keepsPositive: true, boundaryTolerance: 0.125)
        #expect(try plane.contains(.init(x: 10, y: -200, z: 300)))
        #expect(try plane.contains(.init(x: 9.875, y: 20, z: 30)))
        #expect(try !plane.contains(.init(x: 9.75, y: 20, z: 30)))
        #expect(try plane.flipped().contains(.init(x: 9.75, y: 20, z: 30)))
        #expect(throws: SpatialClippingError.invalidTolerance) {
            try HalfSpace3D(point: plane.point, normal: plane.normal, keepsPositive: true, boundaryTolerance: -.infinity)
        }
    }

    @Test("simple concave polygons preserve winding and explicitly include edges and vertices")
    func concavePolygon() throws {
        let vertices = try [(0.0, 0.0), (4, 0), (4, 1), (1, 1), (1, 4), (0, 4)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        for ring in [vertices, Array(vertices.reversed())] {
            let polygon = try SimplePolygon2D(vertices: ring, maximumVertexCount: 6, boundaryTolerance: 0)
            for point in [(0.5, 0.5), (3, 0.5), (0.5, 3), (0, 0), (1, 1), (4, 0.5)] {
                #expect(try polygon.contains(.init(x: point.0, y: point.1)))
            }
            for point in [(2.0, 2.0), (-0.25, 0.5), (4.25, 0.5)] {
                #expect(try !polygon.contains(.init(x: point.0, y: point.1)))
            }
        }
    }

    @Test("degenerate, repeated, self-crossing and over-budget polygons refuse")
    func invalidPolygons() throws {
        let rings: [[(Double, Double)]] = [
            [(0, 0), (1, 0)], [(0, 0), (1, 0), (2, 0)],
            [(0, 0), (1, 0), (1, 1), (0, 0)],
            [(0, 0), (3, 3), (0, 3), (3, 0)],
            [(0, 0), (4, 0), (2, 0), (2, 2)],
        ]
        for ring in rings {
            let vertices = try ring.map { try FinitePoint2D(x: $0.0, y: $0.1) }
            #expect(throws: SpatialClippingError.invalidPolygon) {
                try SimplePolygon2D(vertices: vertices, maximumVertexCount: 10, boundaryTolerance: 0)
            }
        }
        #expect(throws: SpatialClippingError.vertexLimitExceeded) { try polygon(limit: 3) }
        #expect(throws: SpatialClippingError.invalidTolerance) {
            try SimplePolygon2D(vertices: polygon().vertices, maximumVertexCount: 4, boundaryTolerance: .nan)
        }
    }

    @Test("world-fixed prisms support reflected frames and complementary boundary semantics")
    func prism() throws {
        let frame = try CartesianFrame3D(origin: .init(x: 10, y: 20, z: 30),
            xAxis: .init(x: 0, y: 1, z: 0), yAxis: .init(x: 1, y: 0, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let keep = try PolygonalPrism3D(frame: frame, polygon: polygon(), removesInside: false)
        let remove = PolygonalPrism3D(frame: frame, polygon: keep.polygon, removesInside: true)
        for depth in [-100.0, 0, 100] {
            let interior = try FinitePoint3D(x: 11, y: 21, z: depth)
            #expect(try keep.contains(interior) && !remove.contains(interior))
            #expect(try !keep.contains(.init(x: 13, y: 21, z: depth)))
            #expect(try keep.contains(.init(x: 10, y: 20, z: depth)))
            #expect(try !remove.contains(.init(x: 10, y: 20, z: depth)))
        }
    }

    @Test("clipping conjunction is order-independent in samples and refuses excess capacity")
    func conjunction() throws {
        let first = try HalfSpace3D(point: .init(x: 0, y: 0, z: 0), normal: .init(x: 1, y: 0, z: 0),
            keepsPositive: true, boundaryTolerance: 0)
        let second = try HalfSpace3D(point: .init(x: 2, y: 0, z: 0), normal: first.normal,
            keepsPositive: false, boundaryTolerance: 0)
        let a = try RenderVolumeClipping(halfSpaces: [first, second])
        let b = try RenderVolumeClipping(halfSpaces: [second, first])
        for x in [-1.0, 0, 1, 2, 3] {
            let point = try FinitePoint3D(x: x, y: 0, z: 0)
            #expect(try a.contains(point) == (0...2).contains(x))
            #expect(try a.contains(point) == b.contains(point))
        }
        #expect(a.contentIdentity != b.contentIdentity)
        #expect(try RenderVolumeClipping().contains(.init(x: 0, y: 0, z: 0)))
        #expect(throws: RenderVolumeClippingError.capacityExceeded) {
            try RenderVolumeClipping(halfSpaces: Array(repeating: first, count: 7))
        }
    }

    @Test("camera cut construction respects continuous raster, anisotropic spacing and reflected frames")
    func cameraConstruction() throws {
        for viewZ in [-1.0, 1] {
            let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 10, y: 20, z: 30),
                columnDirection: .init(x: 0, y: 1, z: 0), rowDirection: .init(x: 1, y: 0, z: 0),
                viewDirection: .init(x: 0, y: 0, z: viewZ), columnSpacing: 2, rowSpacing: 3, depth: 10)
            let world = try camera.worldPoint(at: .init(x: 1.5, y: -0.5), depthOffset: 4)
            #expect(world == (try FinitePoint3D(x: 8.5, y: 23, z: 30 + 4 * viewZ)))
            #expect(try camera.rasterPosition(of: world) == FinitePoint2D(x: 1.5, y: -0.5))
            let plane = try camera.halfSpace(through: .zero, and: .init(x: 1, y: 0),
                                            keepsPositive: true, boundaryTolerance: 0)
            #expect(plane.normal == (try UnitVector3D(x: 1, y: 0, z: 0)))
            #expect(try plane.contains(.init(x: 11, y: -300, z: 400)))
            #expect(try !plane.contains(.init(x: 9, y: 20, z: 30)))
            let prism = try camera.polygonalPrism(rasterVertices: polygon().vertices,
                maximumVertexCount: 4, removesInside: false, boundaryTolerance: 0)
            #expect(try prism.contains(.init(x: 13, y: 22, z: -300)))
            #expect(try !prism.contains(.init(x: 17, y: 22, z: 300)))
            _ = try camera.translatedByRaster(columns: 40, rows: -30)
            #expect(try prism.contains(.init(x: 13, y: 22, z: 900)))
            #expect(throws: (any Error).self) {
                try camera.halfSpace(through: .zero, and: .zero, keepsPositive: true, boundaryTolerance: 0)
            }
        }
    }

    private func polygon(limit: Int = 4) throws -> SimplePolygon2D {
        try SimplePolygon2D(vertices: [.zero, .init(x: 2, y: 0), .init(x: 2, y: 2), .init(x: 0, y: 2)],
            maximumVertexCount: limit, boundaryTolerance: 0)
    }
}
