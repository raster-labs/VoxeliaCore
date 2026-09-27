// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import Testing
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

struct PlanarMaskRectangleQueryTests {
    @Test("transformed occupied cells retain disconnected islands and empty interior",
          arguments: [0.0, Double.pi / 6, Double.pi / 2], [false, true])
    func membership(angle: Double, reflected: Bool) throws {
        // Only the four corner pixels of a 3x3 mask are occupied.
        let mask = try fixture()
        let viewport = try viewport(angle: angle, reflected: reflected)
        for row in 0..<3 {
            for column in 0..<3 {
                let projected = try viewport.viewportPosition(for: .init(x: Double(column), y: Double(row)))
                let query = try PlanarRectangleQuery(first: projected, second: projected)
                let expected = column != 1 && row != 1
                #expect(try mask.intersects(query, viewport: viewport,
                    maximumPixelCount: 9, maximumRunCount: 4) == expected)
            }
        }
    }

    @Test("resource limits and wrong reference dimensions refuse before early selected hit")
    func limits() throws {
        let mask = try fixture(), viewport = try viewport(angle: 0, reflected: false)
        let selected = try viewport.viewportPosition(for: .zero)
        let query = try PlanarRectangleQuery(first: selected, second: selected)
        #expect(throws: PlanarVoxelBrushError.workLimitExceeded) {
            try mask.intersects(query, viewport: viewport, maximumPixelCount: 8, maximumRunCount: 4)
        }
        #expect(throws: PlanarVoxelBrushError.outputLimitExceeded) {
            try mask.intersects(query, viewport: viewport, maximumPixelCount: 9, maximumRunCount: 3)
        }
        let other = try PlanarBinaryMask.empty(columns: 2, rows: 2, budget: .init(maximumBytes: 1))
        #expect(throws: PlanarVoxelBrushError.invalidParameters) {
            try other.intersects(query, viewport: viewport, maximumPixelCount: 9, maximumRunCount: 4)
        }
    }

    @Test("cancellation refuses an occupied mask query")
    func cancellation() async throws {
        let mask = try fixture(), viewport = try viewport(angle: 0, reflected: false)
        let selected = try viewport.viewportPosition(for: .zero)
        let query = try PlanarRectangleQuery(first: selected, second: selected)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try mask.intersects(query, viewport: viewport, maximumPixelCount: 9, maximumRunCount: 4)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func fixture() throws -> PlanarBinaryMask {
        try .init(columns: 3, rows: 3,
            packedBits: .init(copying: [69, 1], budget: .init(maximumBytes: 2)))
    }

    private func viewport(angle: Double, reflected: Bool) throws -> ScalarPlaneContinuousViewport {
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 3, rows: 3, columnSpacing: 1, rowSpacing: 2)
        let base = try ScalarPlaneViewport(referenceGrid: grid, columns: 60, rows: 40,
            magnification: 1.3, reflectColumns: reflected, displayPixelAspectRatio: 2)
        return try .init(base: base, angleRadians: angle, translation: .init(x: 2.5, y: -1.25))
    }
}
