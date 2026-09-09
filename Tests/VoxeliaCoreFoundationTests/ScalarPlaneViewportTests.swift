// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Shared physical plane and viewport coordinates")
struct ScalarPlaneViewportTests {
    @Test("finite 2D positions reject nonfinite coordinates and canonicalize signed zero")
    func finitePositions() throws {
        let zero = try FinitePoint2D(x: -0.0, y: -0.0)
        #expect(zero == .zero && zero.x.sign == .plus && zero.y.sign == .plus)
        #expect(Set([zero, .zero]).count == 1)
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(throws: SpatialContractError.nonFiniteValue(field: .pointX)) {
                try FinitePoint2D(x: bad, y: 0)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .pointY)) {
                try FinitePoint2D(x: 0, y: bad)
            }
        }
    }

    @Test("physical footprint fit preserves anisotropy and pixel centres")
    func anisotropicFit() throws {
        // Eight by two physical units, centred within an eight by eight viewport.
        let reference = try grid(columns: 4, rows: 2, columnSpacing: 2, rowSpacing: 1)
        let viewport = try ScalarPlaneViewport(referenceGrid: reference, columns: 8, rows: 8)
        try expect(viewport.viewportPosition(for: .init(x: -0.5, y: -0.5)), x: -0.5, y: 2.5)
        try expect(viewport.viewportPosition(for: .init(x: 3.5, y: 1.5)), x: 7.5, y: 4.5)
        try expect(viewport.viewportPosition(for: .zero), x: 0.5, y: 3)
        try expect(viewport.referencePosition(at: .init(x: 3.5, y: 3.5)), x: 1.5, y: 0.5)
        #expect(viewport.grid.columnSpacing == 1 && viewport.grid.rowSpacing == 1)
        #expect(try viewport.grid.frame.origin == FinitePoint3D(x: -0.5, y: -3, z: 0))
        #expect(viewport.referenceGrid == reference)
    }

    @Test("singleton, odd and even grids share centre and footprint conventions")
    func centreConventions() throws {
        for (source, output, expectedFirst) in [(1, 1, 0.0), (1, 4, 1.5), (3, 6, 0.5), (4, 3, -0.125)] {
            let viewport = try ScalarPlaneViewport(referenceGrid: grid(columns: source, rows: source),
                columns: output, rows: output)
            try expect(viewport.viewportPosition(for: .zero), x: expectedFirst, y: expectedFirst)
            try expect(viewport.viewportPosition(for: .init(x: -0.5, y: -0.5)), x: -0.5, y: -0.5)
            try expect(viewport.referencePosition(at: .init(x: Double(output) - 0.5, y: Double(output) - 0.5)),
                x: Double(source) - 0.5, y: Double(source) - 0.5)
        }
    }

    @Test("quarter turns and reflections have exact independently tabulated axes")
    func exactTransforms() throws {
        // Reference 3x3. The top-right sample is (2,0), displacement (1,-1).
        let expected: [[(Double, Double)]] = [
            [(2, 0), (2, 2), (0, 2), (0, 0)],
            [(0, 0), (2, 0), (2, 2), (0, 2)],
            [(2, 2), (0, 2), (0, 0), (2, 0)],
            [(0, 2), (0, 0), (2, 0), (2, 2)],
        ]
        let reference = try grid(columns: 3, rows: 3)
        for flags in 0..<4 {
            for (index, turn) in ScalarPlaneQuarterTurn.allCases.enumerated() {
                let viewport = try ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3,
                    quarterTurn: turn, reflectColumns: flags & 1 != 0, reflectRows: flags & 2 != 0)
                let endpoint = expected[flags][index]
                let point = try viewport.viewportPosition(for: .init(x: 2, y: 0))
                #expect(try point == FinitePoint2D(x: endpoint.0, y: endpoint.1))
                #expect(try viewport.referencePosition(at: point) == FinitePoint2D(x: 2, y: 0))
                #expect(viewport.grid.frame.zAxis == reference.frame.zAxis)
                #expect(viewport.grid.frame.handedness == (flags == 1 || flags == 2 ? .leftHanded : .rightHanded))
                #expect(try viewport.grid.point(column: Int(endpoint.0), row: Int(endpoint.1))
                    == FinitePoint3D(x: 2, y: 0, z: 0))
            }
        }
    }

    @Test("rotation follows fit; zoom and output-pixel translation follow rotation")
    func transformOrder() throws {
        let viewport = try ScalarPlaneViewport(
            referenceGrid: grid(columns: 4, rows: 2, columnSpacing: 2, rowSpacing: 1),
            columns: 8, rows: 4, magnification: 2, translation: .init(x: 5, y: -3),
            quarterTurn: .clockwise90, reflectColumns: true)
        // Reference centre (1.5,.5). Origin displacement (-3,-.5) physical units;
        // reflection and quarter turn yield (.5,3), then zoom and translation.
        try expect(viewport.viewportPosition(for: .zero), x: 9.5, y: 4.5)
        try expect(viewport.viewportPosition(for: .init(x: 1.5, y: 0.5)), x: 8.5, y: -1.5)
        #expect(viewport.grid.columnSpacing == 0.5 && viewport.grid.rowSpacing == 0.5)
        try expect(viewport.referencePosition(at: .init(x: 9.5, y: 4.5)), x: 0, y: 0)
    }

    @Test("oblique output lattice and pointer coordinates identify the same world locations")
    func obliqueWorldMapping() throws {
        let basis = try CartesianFrame3D(origin: .init(x: 10, y: -7, z: 4),
            xAxis: .init(x: 0.6, y: 0.8, z: 0), yAxis: .init(x: -0.8, y: 0.6, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1))
        let reference = try ScalarSamplingGrid(frame: basis, columns: 5, rows: 3,
            columnSpacing: 2, rowSpacing: 0.5)
        for turn in ScalarPlaneQuarterTurn.allCases {
            let viewport = try ScalarPlaneViewport(referenceGrid: reference, columns: 7, rows: 9,
                magnification: 1.25, translation: .init(x: 0.75, y: -2.25),
                quarterTurn: turn, reflectRows: true)
            for row in 0..<9 {
                for column in 0..<7 {
                    let output = try FinitePoint2D(x: Double(column), y: Double(row))
                    let pixel = try viewport.referencePosition(at: output)
                    let world = try viewport.grid.point(column: column, row: row, depthOffset: 3)
                    // Independent expansion of the supplied physical frame, including depth.
                    #expect(abs(world.x - (10 + 1.2 * pixel.x - 0.4 * pixel.y)) < 1e-12)
                    #expect(abs(world.y - (-7 + 1.6 * pixel.x + 0.3 * pixel.y)) < 1e-12)
                    #expect(world.z == 7)
                    try expect(viewport.viewportPosition(for: pixel), x: output.x, y: output.y)
                }
            }
        }
    }

    @Test("finite positions outside both rectangles extrapolate without inventing coverage")
    func extrapolation() throws {
        let viewport = try ScalarPlaneViewport(referenceGrid: grid(columns: 2, rows: 2), columns: 4, rows: 4)
        try expect(viewport.referencePosition(at: .init(x: -100, y: 100)), x: -50.25, y: 49.75)
        try expect(viewport.viewportPosition(for: .init(x: -50.25, y: 49.75)), x: -100, y: 100)
    }

    @Test("transformed grids use the existing sampler and keep absent support absent")
    func numericalSampling() throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (3, 3, 1),
            values: [0, 1, 2, 10, 11, 12, 20, 21, 22]))
        let viewport = try ScalarPlaneViewport(referenceGrid: grid(columns: 3, rows: 3),
            columns: 5, rows: 3, quarterTurn: .clockwise90)
        let request = try ScalarGridSamplingRequest(field: field, grid: viewport.grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
            interpolation: .linear, values: .stored, reduction: .mean)
        let result = try ScalarGridSampling.execute(request,
            budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 15))
        let expected: [Double?] = [nil, 20, 10, 0, nil, nil, 21, 11, 1, nil, nil, 22, 12, 2, nil]
        #expect(result.samples.map { $0?.value } == expected)
        #expect(result.samples.compactMap { $0?.coverage }.allSatisfy { $0 == 1 })
    }

    @Test("identity binds reference, lattice and every requested transform")
    func identity() throws {
        let reference = try grid(columns: 3, rows: 3)
        let baseline = try ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3)
        let variants = try [baseline,
            ScalarPlaneViewport(referenceGrid: reference, columns: 4, rows: 3),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 4),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, magnification: 2),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, translation: .init(x: 1, y: 0)),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, translation: .init(x: 0, y: 1)),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, quarterTurn: .clockwise90),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, reflectColumns: true),
            ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3, reflectRows: true),
            ScalarPlaneViewport(referenceGrid: grid(columns: 3, rows: 3, columnSpacing: 2), columns: 3, rows: 3)]
        #expect(Set(variants.map(\.contentIdentity)).count == variants.count)
        #expect(try ScalarPlaneViewport(referenceGrid: reference, columns: 3, rows: 3,
            translation: .init(x: -0.0, y: 0)) == baseline)
        // Two requests can create the same physical lattice but retain distinct reference authority.
        let largerReference = try grid(columns: 6, rows: 6, columnSpacing: 0.5, rowSpacing: 0.5,
            origin: .init(x: -0.25, y: -0.25, z: 0))
        let equivalent = try ScalarPlaneViewport(referenceGrid: largerReference, columns: 3, rows: 3)
        #expect(equivalent.grid == baseline.grid)
        #expect(equivalent.contentIdentity != baseline.contentIdentity)
    }

    @Test("invalid size, work overflow and unrepresentable scale refuse without allocation")
    func admission() throws {
        let reference = try grid(columns: 2, rows: 2)
        for bad in [0, -1, Int.max] {
            #expect(throws: ImagingContractError.invalidSamplingGrid) {
                try ScalarPlaneViewport(referenceGrid: reference, columns: bad, rows: 2)
            }
        }
        for bad in [0.0, -1, Double.nan, .infinity, .leastNonzeroMagnitude] {
            #expect(throws: ImagingContractError.invalidSamplingGrid) {
                try ScalarPlaneViewport(referenceGrid: reference, columns: 1, rows: 1, magnification: bad)
            }
        }
        #expect(throws: ImagingContractError.samplingWorkOverflow) {
            try ScalarPlaneViewport(referenceGrid: reference, columns: 1 << 32, rows: 1 << 32)
        }
        let wide = try grid(columns: 2, rows: 1, columnSpacing: .greatestFiniteMagnitude)
        #expect(throws: ImagingContractError.invalidSamplingGrid) {
            try ScalarPlaneViewport(referenceGrid: wide, columns: 2, rows: 1)
        }
        #expect(throws: (any Error).self) {
            try ScalarPlaneViewport(referenceGrid: reference, columns: 2, rows: 2,
                magnification: .leastNormalMagnitude, translation: .init(x: .greatestFiniteMagnitude, y: 0))
        }
    }

    private func grid(columns: Int, rows: Int, columnSpacing: Double = 1, rowSpacing: Double = 1,
                      origin: FinitePoint3D? = nil) throws -> ScalarSamplingGrid {
        try ScalarSamplingGrid(frame: .init(origin: origin ?? FinitePoint3D(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
            columns: columns, rows: rows, columnSpacing: columnSpacing, rowSpacing: rowSpacing)
    }

    private func expect(_ actual: FinitePoint2D, x: Double, y: Double) {
        #expect(abs(actual.x - x) < 1e-12)
        #expect(abs(actual.y - y) < 1e-12)
    }
}
