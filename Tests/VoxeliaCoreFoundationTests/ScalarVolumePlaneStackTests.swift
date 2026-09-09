// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Complete voxel support and bounded virtual plane stacks")
struct ScalarVolumePlaneStackTests {
    @Test("aligned anisotropic geometry preserves all acquired centres and full voxel support")
    func alignedBoundsAndCentres() throws {
        let geometry = try source()
        let stack = try makeStack(geometry, spacing: geometry.spacing)
        expectPoint(stack.projection.sampleCenters.minimum, 10, 20, 30)
        expectPoint(stack.projection.sampleCenters.maximum, 14, 23, 45)
        expectPoint(stack.projection.voxelSupport.minimum, 9, 18.5, 27.5)
        expectPoint(stack.projection.voxelSupport.maximum, 15, 24.5, 47.5)
        #expect(stack.firstGrid.columns == 3 && stack.firstGrid.rows == 2 && stack.planeCount == 4)
        #expect(stack.planeSpacing == 5)
        for z in 0..<4 {
            let grid = try stack.grid(at: z)
            for y in 0..<2 {
                for x in 0..<3 {
                    expectPoint(try grid.point(column: x, row: y),
                        10 + Double(x) * 2, 20 + Double(y) * 3, 30 + Double(z) * 5)
                }
            }
        }
    }

    @Test("oblique projected bounds match an independently derived rotated rectangle")
    func obliqueSupport() throws {
        let s = 0.5.squareRoot()
        let geometry = try source(x: .init(x: s, y: s, z: 0), y: .init(x: -s, y: s, z: 0))
        let frame = try axes(origin: geometry.frame.origin)
        let projection = try VoxelGridProjection(geometry: geometry, onto: frame)
        expectPoint(projection.sampleCenters.minimum, -3 * s, 0, 0)
        expectPoint(projection.sampleCenters.maximum, 4 * s, 7 * s, 15)
        expectPoint(projection.voxelSupport.minimum, -5.5 * s, -2.5 * s, -2.5)
        expectPoint(projection.voxelSupport.maximum, 6.5 * s, 9.5 * s, 17.5)
        let stack = try ScalarVolumePlaneStack(geometry: geometry, frame: frame,
            maximumSpacing: .init(x: 1, y: 1, z: 2), maximumCounts: .init(x: 20, y: 20, z: 20))
        #expect(stack.firstGrid.columns == 9 && stack.firstGrid.rows == 9 && stack.planeCount == 9)
        #expect(stack.firstGrid.columnSpacing <= 1 && stack.firstGrid.rowSpacing <= 1 && stack.planeSpacing <= 2)
        expectPoint(try projection.worldToProjected.transform(stack.firstGrid.frame.origin),
            -5.5 * s + 12 * s / 18, -2.5 * s + 12 * s / 18, 0)
        expectPoint(try projection.worldToProjected.transform(stack.grid(at: 8).frame.origin),
            -5.5 * s + 12 * s / 18, -2.5 * s + 12 * s / 18, 15)
    }

    @Test("reflected frames preserve geometry and translated frame origins retain world coordinates")
    func reflectedAndTranslatedFrames() throws {
        let geometry = try source()
        let reflected = try CartesianFrame3D(origin: .init(x: 1, y: 2, z: 3),
            xAxis: .init(x: -1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let stack = try ScalarVolumePlaneStack(geometry: geometry, frame: reflected,
            maximumSpacing: geometry.spacing, maximumCounts: .init(x: 3, y: 2, z: 4))
        #expect(stack.firstGrid.frame.handedness == .leftHanded)
        expectPoint(stack.firstGrid.frame.origin, 14, 20, 30)
        expectPoint(try stack.grid(at: 3).point(column: 2, row: 1), 10, 23, 45)
        let local = try FinitePoint3D(x: -12, y: 7, z: 18)
        let world = try stack.projection.projectedToWorld.transform(local)
        expectPoint(world, 13, 9, 21)
        #expect(try stack.projection.worldToProjected.transform(world) == local)
        let translated = try makeStack(geometry, spacing: geometry.spacing, origin: geometry.frame.origin)
        #expect(translated.firstGrid == (try makeStack(geometry, spacing: geometry.spacing)).firstGrid)
    }

    @Test("singleton axes retain physical support without inventing depth", arguments: [(1, 1, 1), (3, 2, 1), (1, 3, 2)])
    func singletonAxes(dimensions: (Int, Int, Int)) throws {
        let geometry = try source(dimensions: .init(x: dimensions.0, y: dimensions.1, z: dimensions.2))
        let stack = try makeStack(geometry, spacing: geometry.spacing)
        #expect(stack.firstGrid.columns == dimensions.0 && stack.firstGrid.rows == dimensions.1)
        #expect(stack.planeCount == dimensions.2)
        #expect(stack.planeSpacing == (dimensions.2 == 1 ? 0 : 5))
        #expect(stack.projection.voxelSupport.extent.x == Double(dimensions.0) * 2)
        #expect(stack.projection.voxelSupport.extent.y == Double(dimensions.1) * 3)
        #expect(stack.projection.voxelSupport.extent.z == Double(dimensions.2) * 5)
        expectPoint(stack.firstGrid.frame.origin, 10, 20, 30)
    }

    @Test("limits refuse instead of reducing counts or increasing spacing")
    func countLimits() throws {
        let geometry = try source()
        let frame = try axes()
        for counts in [(2, 2, 4), (3, 1, 4), (3, 2, 3)] {
            #expect(throws: ImagingContractError.self) {
                try ScalarVolumePlaneStack(geometry: geometry, frame: frame, maximumSpacing: geometry.spacing,
                    maximumCounts: .init(x: counts.0, y: counts.1, z: counts.2))
            }
        }
        #expect(throws: ImagingContractError.self) {
            try ScalarVolumePlaneStack(geometry: geometry, frame: frame,
                maximumSpacing: .init(x: 1e-100, y: 1, z: 1), maximumCounts: .init(x: 10, y: 10, z: 10))
        }
        let refined = try makeStack(geometry, spacing: .init(x: 1, y: 1, z: 1))
        #expect(refined.firstGrid.columns == 6 && refined.firstGrid.rows == 6 && refined.planeCount == 16)
        expectPoint(refined.firstGrid.frame.origin, 9.5, 19, 30)
    }

    @Test("unrepresentable half-index bounds and collapsed projected support refuse")
    func unrepresentableGeometry() throws {
        let frame = try axes()
        let enormous = try source(dimensions: .init(x: 1 << 53, y: 1, z: 1))
        #expect(throws: ImagingContractError.self) { try VoxelGridProjection(geometry: enormous, onto: frame) }
        let collapsed = try source(dimensions: .init(x: 1, y: 1, z: 1), origin: .init(x: 1e300, y: 0, z: 0))
        #expect(throws: ImagingContractError.self) { try VoxelGridProjection(geometry: collapsed, onto: frame) }
    }

    @Test("stack identity binds limits and spacing; indexing never clamps")
    func identityAndIndexing() throws {
        let geometry = try source()
        let stack = try makeStack(geometry, spacing: geometry.spacing)
        #expect(stack == (try makeStack(geometry, spacing: geometry.spacing)))
        let differentLimit = try ScalarVolumePlaneStack(geometry: geometry, frame: axes(),
            maximumSpacing: geometry.spacing, maximumCounts: .init(x: 3, y: 2, z: 4))
        #expect(stack.firstGrid == differentLimit.firstGrid && stack.depth == differentLimit.depth)
        #expect(stack.contentIdentity != differentLimit.contentIdentity)
        #expect(stack.contentIdentity != (try makeStack(geometry, spacing: .init(x: 1, y: 1, z: 1))).contentIdentity)
        for index in [-1, 4, Int.max] {
            #expect(throws: ImagingContractError.indexOutOfBounds(axis: .z, index: index, upperBound: 4)) {
                try stack.grid(at: index)
            }
        }
    }

    @Test("the common viewport fits support edges and retains the same sampling frame")
    func commonViewportComposition() throws {
        let geometry = try source()
        let stack = try makeStack(geometry, spacing: geometry.spacing)
        let viewport = try ScalarPlaneViewport(referenceGrid: stack.grid(at: 2), columns: 60, rows: 40)
        let corner = try viewport.viewportPosition(for: .init(x: -0.5, y: -0.5))
        #expect(abs(corner.x - 9.5) < 1e-12 && abs(corner.y + 0.5) < 1e-12)
        expectPoint(try viewport.grid.point(column: 10, row: 0), 9.075, 18.575, 40)
        #expect(abs(viewport.grid.columnSpacing - 0.15) < 1e-12)
    }

    private func source(dimensions: VolumeDimensions? = nil, origin: FinitePoint3D? = nil,
                        x: UnitVector3D? = nil, y: UnitVector3D? = nil) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(dimensions: dimensions ?? .init(x: 3, y: 2, z: 4),
            origin: origin ?? .init(x: 10, y: 20, z: 30),
            xDirection: x ?? .init(x: 1, y: 0, z: 0), yDirection: y ?? .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 2, y: 3, z: 5))
    }

    private func axes(origin: FinitePoint3D? = nil) throws -> CartesianFrame3D {
        try CartesianFrame3D(origin: origin ?? .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }

    private func makeStack(_ geometry: VoxelCenterGeometry, spacing: VoxelSpacing3D,
                           origin: FinitePoint3D? = nil) throws -> ScalarVolumePlaneStack {
        try ScalarVolumePlaneStack(geometry: geometry, frame: axes(origin: origin), maximumSpacing: spacing,
            maximumCounts: .init(x: 100, y: 100, z: 100))
    }

    private func expectPoint(_ point: FinitePoint3D, _ x: Double, _ y: Double, _ z: Double) {
        #expect(abs(point.x - x) < 1e-12 && abs(point.y - y) < 1e-12 && abs(point.z - z) < 1e-12)
    }
}
