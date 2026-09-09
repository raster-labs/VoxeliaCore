// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Continuous sampling coordinates")
struct SamplingCoordinatesTests {
    @Test("subpixel positions preserve rotated, reflected and anisotropic geometry")
    func continuousGeometry() throws {
        let frame = try CartesianFrame3D(origin: .init(x: 10, y: 20, z: 30),
            xAxis: .init(x: 0, y: 1, z: 0), yAxis: .init(x: 1, y: 0, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 5, rows: 7, columnSpacing: 2, rowSpacing: 3)
        let projection = try ScalarPlaneProjection(grid: grid)
        let point = try projection.worldPosition(at: .init(x: 1.25, y: 2.5), depthOffset: -4)
        #expect(point == (try FinitePoint3D(x: 17.5, y: 22.5, z: 26)))
        let inverse = try projection.planePosition(of: point)
        #expect(inverse.pixel == (try FinitePoint2D(x: 1.25, y: 2.5)))
        #expect(inverse.depthOffset == -4)
        for row in 0..<7 {
            for column in 0..<5 {
                #expect(try projection.worldPosition(at: .init(x: Double(column), y: Double(row)))
                    == grid.point(column: column, row: row))
            }
        }
    }

    @Test("large origins retain representable local displacements")
    func largeOrigin() throws {
        let frame = try axes(origin: .init(x: 1e15, y: -1e15, z: 1e15))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 8, rows: 8, columnSpacing: 0.25, rowSpacing: 2)
        let position = try ScalarPlaneProjection(grid: grid).planePosition(of: .init(x: 1e15 + 0.75,
            y: -1e15 + 5, z: 1e15 - 2))
        #expect(position.pixel == (try FinitePoint2D(x: 3, y: 2.5)))
        #expect(position.depthOffset == -2)
    }

    @Test("inversion does not mistake extreme plane spacing for an ill-conditioned frame")
    func separateSpacing() throws {
        let grid = try ScalarSamplingGrid(frame: axes(), columns: 2, rows: 2,
            columnSpacing: 1e-20, rowSpacing: 1e20)
        let position = try ScalarPlaneProjection(grid: grid).planePosition(of: .init(x: 1e-20, y: 1e20, z: 0))
        #expect(position.pixel == (try FinitePoint2D(x: 1, y: 1)))
    }

    @Test("plane support is half-open and projection never silently clips")
    func supportAndOverflow() throws {
        let projection = try ScalarPlaneProjection(grid: .init(frame: axes(), columns: 3, rows: 2,
            columnSpacing: 2, rowSpacing: 3))
        #expect(projection.contains(try .init(x: -0.5, y: -0.5)))
        #expect(!projection.contains(try .init(x: 2.5, y: 0)))
        #expect(!projection.contains(try .init(x: 0, y: 1.5)))
        #expect(try projection.worldPosition(at: .init(x: 10, y: -2)) == .init(x: 20, y: -6, z: 0))
        #expect(throws: (any Error).self) {
            try projection.worldPosition(at: .init(x: .greatestFiniteMagnitude, y: 0))
        }
        #expect(throws: (any Error).self) {
            try projection.worldPosition(at: .zero, depthOffset: .infinity)
        }
    }

    @Test("oblique voxel support excludes bounding-rectangle corners")
    func obliqueVoxelSupport() throws {
        let s = 0.5.squareRoot()
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 3, z: 2),
            origin: .init(x: 10, y: 20, z: 30), xDirection: .init(x: s, y: s, z: 0),
            yDirection: .init(x: -s, y: s, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 2, y: 3, z: 5))
        let projection = try VoxelCoordinateProjection(geometry: geometry)
        let index = try projection.indexPosition(of: .init(x: 10 - s, y: 20 + 5 * s, z: 32.5))
        #expect(abs(index.x - 1) < 1e-12 && abs(index.y - 1) < 1e-12 && index.z == 0.5)
        #expect(try projection.contains(.init(x: 10 - s, y: 20 + 5 * s, z: 32.5)))
        #expect(try !projection.contains(.init(x: 10 - 7 * s, y: 20 - 2 * s, z: 30)))
        #expect(try !projection.contains(.init(x: 10, y: 20, z: 37.5)))
    }

    @Test("nearest planes have explicit endpoint policy and increasing-index halfway ties")
    func nearestPlanes() throws {
        let stack = try makeStack(planes: 4)
        #expect(try stack.nearestPlaneIndex(to: .init(x: 100, y: -100, z: 2.5), clampingToEndpoints: false) == 1)
        #expect(try stack.nearestPlaneIndex(to: .init(x: 0, y: 0, z: 12.5), clampingToEndpoints: false) == 3)
        #expect(try stack.nearestPlaneIndex(to: .init(x: 0, y: 0, z: -2), clampingToEndpoints: true) == 0)
        #expect(try stack.nearestPlaneIndex(to: .init(x: 0, y: 0, z: 100), clampingToEndpoints: true) == 3)
        #expect(throws: ImagingContractError.invalidSamplingDepth) {
            try stack.nearestPlaneIndex(to: .init(x: 0, y: 0, z: -2), clampingToEndpoints: false)
        }
        let singleton = try makeStack(planes: 1)
        #expect(try singleton.nearestPlaneIndex(to: .init(x: 0, y: 0, z: 0), clampingToEndpoints: false) == 0)
        #expect(try singleton.nearestPlaneIndex(to: .init(x: 0, y: 0, z: 2), clampingToEndpoints: true) == 0)
        #expect(throws: ImagingContractError.invalidSamplingDepth) {
            try singleton.nearestPlaneIndex(to: .init(x: 0, y: 0, z: 2), clampingToEndpoints: false)
        }
    }

    private func axes(origin: FinitePoint3D? = nil) throws -> CartesianFrame3D {
        try CartesianFrame3D(origin: origin ?? .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }

    private func makeStack(planes: Int) throws -> ScalarVolumePlaneStack {
        let frame = try axes()
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 2, z: planes), origin: frame.origin,
            xDirection: frame.xAxis, yDirection: frame.yAxis, zDirection: frame.zAxis,
            spacing: .init(x: 2, y: 3, z: 5))
        return try ScalarVolumePlaneStack(geometry: geometry, frame: frame, maximumSpacing: geometry.spacing,
            maximumCounts: geometry.dimensions)
    }
}
