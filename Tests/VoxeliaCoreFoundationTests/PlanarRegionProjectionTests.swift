// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import Foundation
import Testing
import VoxeliaImaging
import VoxeliaSpatial

struct PlanarRegionProjectionTests {
    @Test("ellipse retains rotated and reflected axes rather than the projected corner bounds",
          arguments: [0.0, Double.pi / 4, Double.pi / 2], [false, true])
    func ellipse(angle: Double, reflected: Bool) throws {
        let viewport = try viewport(angle: angle, reflected: reflected)
        let region = try PlanarSampleRegion.ellipse(center: .init(x: 1.5, y: 1.5),
            radiusColumn: 1, radiusRow: 0.5)
        let projection = try region.projected(in: viewport, maximumPointCount: 4)
        guard case .ellipse(let transform) = projection else { Issue.record("lost ellipse primitive"); return }
        let sign = reflected ? -1.0 : 1.0
        let column = try transform.transform(FinitePoint3D(x: 1, y: 0, z: 0))
        #expect(abs(column.x - (1.5 + sign * cos(angle))) < 1e-12)
        #expect(abs(column.y - (1.5 + sign * sin(angle))) < 1e-12)
        for (x, y, included) in [(0.0, 0.0, true), (0.2, 0.2, true), (0.9, 0.45, false)] {
            let point = try FinitePoint2D(x: 1.5 + sign * x * cos(angle) - y * sin(angle),
                y: 1.5 + sign * x * sin(angle) + y * cos(angle))
            #expect(try projection.intersects(.init(first: point, second: point), maximumPointCount: 4) == included)
        }
    }

    @Test("exact disk intersection includes tangency, edge crossings and both containment directions")
    func intersection() throws {
        let projection = PlanarRegionProjection.ellipse(.identity)
        for (x1, y1, x2, y2, hit) in [(-2.0, 1.0, 2.0, 1.0, true), (-2, 1.01, 2, 1.01, false),
            (-2, -2, 2, 2, true), (0.1, 0.1, 0.2, 0.2, true), (0.9, 0.9, 1.1, 1.1, false),
            (-2, -0.1, 2, 0.1, true), (1, 0, 1, 0, true)] {
            let query = try PlanarRectangleQuery(first: .init(x: x1, y: y1), second: .init(x: x2, y: y2))
            #expect(try projection.intersects(query, maximumPointCount: 4) == hit)
        }
    }

    @Test("rectangle projection retains all four transformed vertices")
    func rectangle() throws {
        let points = try [(0.5, 1.0), (2.5, 1.0), (2.5, 2.0), (0.5, 2.0)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        let region = try PlanarSampleRegion.polygon(.init(vertices: points, maximumVertexCount: 4,
            boundaryTolerance: 0))
        let projection = try region.projected(in: viewport(angle: .pi / 2, reflected: false), maximumPointCount: 4)
        guard case .polygon(let actual) = projection else { Issue.record("lost polygon"); return }
        let expected = [(2.0, 0.5), (2.0, 2.5), (1.0, 2.5), (1.0, 0.5)]
        #expect(actual.count == 4)
        for (point, value) in zip(actual, expected) {
            #expect(abs(point.x - value.0) < 1e-12 && abs(point.y - value.1) < 1e-12)
        }
    }

    @Test("projection limits, unsupported masks and nonplanar transforms refuse")
    func refusals() throws {
        let region = try PlanarSampleRegion.ellipse(center: .init(x: 1.5, y: 1.5),
            radiusColumn: 1, radiusRow: 0.5)
        #expect(throws: PlanarRegionProjectionError.pointLimitExceeded) {
            try region.projected(in: viewport(angle: 0, reflected: false), maximumPointCount: 3)
        }
        let query = try PlanarRectangleQuery(first: .zero, second: .zero)
        #expect(throws: PlanarRegionProjectionError.pointLimitExceeded) {
            try PlanarRegionProjection.ellipse(.identity).intersects(query, maximumPointCount: 3)
        }
        let mask = try PlanarSampleRegion.mask(.empty(columns: 2, rows: 2, budget: .init(maximumBytes: 1)))
        #expect(throws: PlanarRegionProjectionError.maskRequiresMembership) {
            try mask.projected(in: viewport(angle: 0, reflected: false), maximumPointCount: 4)
        }
        let nonplanar = try AffineTransform3D(rowMajor: [1, 0, 0, 0, 0, 1, 0, 0,
            0.5, 0, 1, 0, 0, 0, 0, 1])
        #expect(throws: PlanarRegionProjectionError.invalidEllipseTransform) {
            try PlanarRegionProjection.ellipse(nonplanar).intersects(query, maximumPointCount: 4)
        }
    }

    @Test("cancelled projection and query refuse before returning geometry")
    @MainActor func cancellation() async throws {
        let region = try PlanarSampleRegion.ellipse(center: .init(x: 1.5, y: 1.5),
            radiusColumn: 1, radiusRow: 0.5)
        let viewport = try viewport(angle: 0, reflected: false)
        let task = Task { try region.projected(in: viewport, maximumPointCount: 4) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let query = try PlanarRectangleQuery(first: .zero, second: .zero)
        let picking = Task { try PlanarRegionProjection.ellipse(.identity).intersects(query, maximumPointCount: 4) }
        picking.cancel()
        await #expect(throws: CancellationError.self) { try await picking.value }
    }

    private func viewport(angle: Double, reflected: Bool) throws -> ScalarPlaneContinuousViewport {
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 4, rows: 4, columnSpacing: 1, rowSpacing: 1)
        return try .init(base: .init(referenceGrid: grid, columns: 4, rows: 4, reflectColumns: reflected),
            angleRadians: angle)
    }
}
