// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Display pixel aspect independent of sampling geometry")
struct ScalarPlaneDisplayAspectTests {
    @Test("non-square displayed pixels keep source sample indices unchanged")
    func indexGeometry() throws {
        let source = try grid(columns: 4, rows: 2)
        let view = try ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8,
            displayPixelAspectRatio: 2)
        #expect(try view.viewportPosition(for: .init(x: -0.5, y: -0.5)) == FinitePoint2D(x: -0.5, y: -0.5))
        #expect(try view.viewportPosition(for: .init(x: 3.5, y: 1.5)) == FinitePoint2D(x: 7.5, y: 7.5))
        #expect(try view.viewportPosition(for: .zero) == FinitePoint2D(x: 0.5, y: 1.5))
        #expect(view.referenceGrid == source)
        #expect(view.grid.columnSpacing == 0.5 && view.grid.rowSpacing == 0.25)
        #expect(try view.grid.frame.origin == FinitePoint3D(x: -0.25, y: -0.375, z: 0))
    }

    @Test("oblique sampling, picking, rotation and reflection share the same source coordinates")
    func transformedCoordinates() throws {
        let frame = try CartesianFrame3D(origin: .init(x: 10, y: -7, z: 4),
            xAxis: .init(x: 0.6, y: 0.8, z: 0), yAxis: .init(x: -0.8, y: 0.6, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1))
        let source = try ScalarSamplingGrid(frame: frame, columns: 5, rows: 3,
            columnSpacing: 2, rowSpacing: 0.5)
        for turn in ScalarPlaneQuarterTurn.allCases {
            for flags in 0..<4 {
                let view = try ScalarPlaneViewport(referenceGrid: source, columns: 7, rows: 9,
                    magnification: 1.25, translation: .init(x: 0.75, y: -2.25),
                    quarterTurn: turn, reflectColumns: flags & 1 != 0, reflectRows: flags & 2 != 0,
                    displayPixelAspectRatio: 3)
                for row in 0..<9 {
                    for column in 0..<7 {
                        let output = try FinitePoint2D(x: Double(column), y: Double(row))
                        let index = try view.referencePosition(at: output)
                        let world = try view.grid.point(column: column, row: row, depthOffset: 3)
                        #expect(abs(world.x - (10 + 1.2 * index.x - 0.4 * index.y)) < 1e-12)
                        #expect(abs(world.y - (-7 + 1.6 * index.x + 0.3 * index.y)) < 1e-12)
                        #expect(world.z == 7)
                        let back = try view.viewportPosition(for: index)
                        #expect(abs(back.x - output.x) < 1e-12 && abs(back.y - output.y) < 1e-12)
                    }
                }
            }
        }
    }

    @Test("aspect-controlled display uses the existing bounded sampler")
    func sampling() throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(
            dimensions: (2, 2, 1), values: [10, 20, 30, 40]))
        let view = try ScalarPlaneViewport(referenceGrid: grid(columns: 2, rows: 2),
            columns: 2, rows: 4, displayPixelAspectRatio: 2)
        let request = try ScalarGridSamplingRequest(field: field, grid: view.grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .linear,
            values: .stored, reduction: .mean)
        let result = try ScalarGridSampling.execute(request,
            budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 8))
        #expect(result.samples.map { $0?.value } == [10, 20, 15, 25, 25, 35, 30, 40])
        #expect(result.samples.compactMap { $0?.coverage }.allSatisfy { $0 == 1 })
    }

    @Test("a native plane grid retains the exact backing slice and source sample coordinates")
    func nativePlaneGrid() throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(
            dimensions: (2, 2, 2), values: [10, 20, 30, 40, 50, 60, 70, 80]))
        let plane = try NativeScalarPlane(field: field, zIndex: 1)
        let grid = try plane.samplingGrid()
        #expect(grid.columns == 2 && grid.rows == 2)
        #expect(try grid.point(column: 1, row: 1) == plane.worldCenter(x: 1, y: 1))
        #expect(try grid.point(column: 1, row: 1) == FinitePoint3D(x: 1, y: 1, z: 1))
        let request = try ScalarGridSamplingRequest(field: field, grid: grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .nearest,
            values: .stored, reduction: .mean)
        let result = try ScalarGridSampling.execute(request,
            budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 4))
        #expect(result.samples.map { $0?.value } == [50, 60, 70, 80])
    }

    @Test("explicit aspect is validated and identity-bound without changing absent-option geometry")
    func validationAndIdentity() throws {
        let source = try grid(columns: 4, rows: 2)
        for invalid in [0, -1, Double.nan, .infinity, .greatestFiniteMagnitude, .leastNonzeroMagnitude] {
            #expect(throws: ImagingContractError.invalidSamplingGrid) {
                try ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8,
                    displayPixelAspectRatio: invalid)
            }
        }
        let defaultView = try ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8)
        let square = try ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8,
            displayPixelAspectRatio: 1)
        let tall = try ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8,
            displayPixelAspectRatio: 2)
        #expect(defaultView.grid == square.grid)
        #expect(tall.contentIdentity != square.contentIdentity)
        #expect(try tall == ScalarPlaneViewport(referenceGrid: source, columns: 8, rows: 8,
            displayPixelAspectRatio: 2))
        #expect(defaultView.displayPixelAspectRatio == nil && tall.displayPixelAspectRatio == 2)
    }

    private func grid(columns: Int, rows: Int) throws -> ScalarSamplingGrid {
        try ScalarSamplingGrid(frame: .init(origin: .init(x: 0, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1)), columns: columns, rows: rows,
            columnSpacing: 1, rowSpacing: 1)
    }
}
