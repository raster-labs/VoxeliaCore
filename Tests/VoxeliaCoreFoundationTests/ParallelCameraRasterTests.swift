// SPDX-License-Identifier: MIT
import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Parallel camera raster preservation")
struct ParallelCameraRasterTests {
    private func camera(reflected: Bool = false, columnSpacing: Double = 2,
                        rowSpacing: Double = 3) throws -> ParallelRenderCamera {
        try ParallelRenderCamera(nearPlaneOrigin: .init(x: 10, y: 20, z: 30),
            columnDirection: .init(x: 0.6, y: 0.8, z: 0),
            rowDirection: .init(x: -0.8, y: 0.6, z: 0),
            viewDirection: .init(x: 0, y: 0, z: reflected ? -1 : 1),
            columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: 17)
    }

    @Test("unequal integer aspect ratios retain both physical extents")
    func pixelSupport() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let target = try RenderViewport(columns: 3, rows: 2)
        let original = try camera()
        let result = try original.resampled(from: source, to: target, preserving: .pixelSupport)
        #expect(result.columnSpacing == 14.0 / 3)
        #expect(result.rowSpacing == 7.5)
        // Independent world coordinates of the physical rectangle corners.
        try expectPoint(point(result, column: -0.5, row: -0.5), [10.6, 18.3, 30])
        try expectPoint(point(result, column: 2.5, row: 1.5), [7, 38.5, 30])
        try expectPoint(result.nearPlaneCenter(in: target), [8.8, 28.4, 30])
        try expectPoint(result.farPlaneCenter(in: target), [8.8, 28.4, 47])
        #expect(result.contentIdentity != original.contentIdentity)
    }

    @Test("endpoint policy preserves all four outer rays under aspect rounding")
    func rayEndpoints() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let target = try RenderViewport(columns: 4, rows: 3)
        let original = try camera()
        let result = try original.resampled(from: source, to: target, preserving: .rayEndpoints)
        #expect(result.columnSpacing == 4 && result.rowSpacing == 6)
        #expect(result.nearPlaneOrigin == original.nearPlaneOrigin)
        for (column, row, expected) in [(0, 0, [10.0, 20, 30]), (3, 0, [17.2, 29.6, 30]),
                                        (0, 2, [0.4, 27.2, 30]), (3, 2, [7.6, 36.8, 30])] {
            let ray = try result.ray(column: column, row: row, viewport: target)
            try expectPoint(ray.start, expected)
            #expect(ray.direction == original.viewDirection && ray.length == 17)
        }
    }

    @Test("pixel support survives odd even singleton and reflected raster round trips")
    func roundTrips() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        for reflected in [false, true] {
            let original = try camera(reflected: reflected)
            for (columns, rows) in [(1, 1), (1, 8), (6, 1), (2, 4), (11, 9)] {
                let target = try RenderViewport(columns: columns, rows: rows)
                let result = try original.resampled(from: source, to: target, preserving: .pixelSupport)
                #expect(result.columnDirection == original.columnDirection)
                #expect(result.rowDirection == original.rowDirection)
                #expect(result.viewDirection == original.viewDirection && result.depth == original.depth)
                try expectPoint(result.nearPlaneCenter(in: target), [8.8, 28.4, 30])
                let replay = try result.resampled(from: target, to: source, preserving: .pixelSupport)
                try expectPoint(replay.nearPlaneOrigin, [10, 20, 30])
                #expect(abs(replay.columnSpacing - 2) < 1e-12 && abs(replay.rowSpacing - 3) < 1e-12)
            }
        }
    }

    @Test("unchanged raster returns the exact camera for either policy")
    func unchanged() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let original = try camera(reflected: true)
        for policy: ParallelCameraRasterPreservation in [.pixelSupport, .rayEndpoints] {
            #expect(try original.resampled(from: source, to: source, preserving: policy) == original)
        }
    }

    @Test("endpoint singleton axes remain singleton and incompatible changes refuse")
    func singletonEndpoints() throws {
        let original = try camera()
        for (columns, rows, outColumns, outRows) in [(1, 5, 1, 3), (7, 1, 4, 1)] {
            let source = try RenderViewport(columns: columns, rows: rows)
            let target = try RenderViewport(columns: outColumns, rows: outRows)
            let result = try original.resampled(from: source, to: target, preserving: .rayEndpoints)
            #expect(result.columnSpacing == (columns == 1 ? 2 : 4))
            #expect(result.rowSpacing == (rows == 1 ? 3 : 6))
            #expect(result.nearPlaneOrigin == original.nearPlaneOrigin)
        }
        for (columns, rows, outColumns, outRows) in [(1, 5, 2, 3), (7, 1, 4, 2),
                                                    (7, 5, 1, 3), (7, 5, 4, 1)] {
            let source = try RenderViewport(columns: columns, rows: rows)
            let target = try RenderViewport(columns: outColumns, rows: outRows)
            #expect(throws: ParallelCameraRasterError.incompatibleSingletonAxis) {
                try original.resampled(from: source, to: target, preserving: .rayEndpoints)
            }
        }
    }

    @Test("unrepresentable raster extents and spacing underflow refuse")
    func refusals() throws {
        let huge = try camera(columnSpacing: .greatestFiniteMagnitude)
        let source = try RenderViewport(columns: 3, rows: 1)
        let target = try RenderViewport(columns: 2, rows: 1)
        for policy: ParallelCameraRasterPreservation in [.pixelSupport, .rayEndpoints] {
            #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
                try huge.resampled(from: source, to: target, preserving: policy)
            }
        }
        let tiny = try camera(columnSpacing: .leastNonzeroMagnitude)
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try tiny.resampled(from: .init(columns: 1, rows: 1),
                to: .init(columns: 3, rows: 1), preserving: .pixelSupport)
        }
    }

    @Test("the policies deliberately preserve different geometric boundaries")
    func distinctPolicies() throws {
        let original = try camera()
        let source = try RenderViewport(columns: 7, rows: 5)
        let target = try RenderViewport(columns: 4, rows: 3)
        let support = try original.resampled(from: source, to: target, preserving: .pixelSupport)
        let endpoints = try original.resampled(from: source, to: target, preserving: .rayEndpoints)
        #expect(support.contentIdentity != endpoints.contentIdentity)
        #expect(support.columnSpacing * 4 == 14 && endpoints.columnSpacing * 3 == 12)
        #expect(support.rowSpacing * 3 == 15 && endpoints.rowSpacing * 2 == 12)
    }

    private func point(_ camera: ParallelRenderCamera, column: Double, row: Double) throws -> FinitePoint3D {
        try camera.nearPlaneOrigin.adding(camera.columnDirection.vector.scaled(by: column * camera.columnSpacing))
            .adding(camera.rowDirection.vector.scaled(by: row * camera.rowSpacing))
    }

    private func expectPoint(_ point: FinitePoint3D, _ expected: [Double]) throws {
        #expect(abs(point.x - expected[0]) < 1e-11)
        #expect(abs(point.y - expected[1]) < 1e-11)
        #expect(abs(point.z - expected[2]) < 1e-11)
    }
}
