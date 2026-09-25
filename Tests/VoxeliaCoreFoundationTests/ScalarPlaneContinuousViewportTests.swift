// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Continuous viewport sampling and picking")
struct ScalarPlaneContinuousViewportTests {
    @Test("zero rotation retains historical identity and exact sampling grid")
    func zero() throws {
        let base = try viewport(aspect: 2)
        let value = try ScalarPlaneContinuousViewport(base: base, angleRadians: -0.0)
        #expect(value.contentIdentity == base.contentIdentity)
        #expect(try value.samplingGeometry(maximumRowCount: 5) == .plane(base.grid))
        #expect(try value.referencePosition(at: .zero) == base.referencePosition(at: .zero))
        for angle in [Double.nan, .infinity, -.infinity] {
            #expect(throws: ImagingContractError.invalidSamplingGrid) {
                try ScalarPlaneContinuousViewport(base: base, angleRadians: angle)
            }
        }
    }

    @Test("analytic display rotation and inverse sampling agree with non-square pixel aspect",
          arguments: [1.0, 2.0, 0.5])
    func analytic(aspect: Double) throws {
        let base = try viewport(aspect: aspect)
        let angle = Double.pi / 3
        let value = try ScalarPlaneContinuousViewport(base: base, angleRadians: angle,
            translation: .init(x: 0.25, y: -0.75))
        let geometry = try value.samplingGeometry(maximumRowCount: 5)
        guard case .rows(let rows) = geometry else { Issue.record("Nonzero angle must use row geometry"); return }
        let cosine = 0.5, sine = sqrt(3) / 2
        for row in 0..<5 {
            for column in 0..<7 {
                let output = try FinitePoint2D(x: Double(column), y: Double(row))
                let dx = output.x - 3 - 0.25, dy = output.y - 2 + 0.75
                let unrotated = try FinitePoint2D(x: 3 + cosine * dx + sine * dy,
                    y: 2 - sine * dx + cosine * dy)
                let expected = try base.referencePosition(at: unrotated)
                let actual = try value.referencePosition(at: output)
                #expect(abs(actual.x - expected.x) < 1e-10 && abs(actual.y - expected.y) < 1e-10)
                let roundtrip = try value.viewportPosition(for: actual)
                #expect(abs(roundtrip.x - output.x) < 1e-10 && abs(roundtrip.y - output.y) < 1e-10)
                let sampled = try rows.point(column: column, row: row)
                // The independent reference grid has unit world spacing and zero origin.
                #expect(abs(sampled.x - expected.x) < 1e-10 && abs(sampled.y - expected.y) < 1e-10)
                #expect(sampled.z == 0)
            }
        }
        #expect(value.contentIdentity != base.contentIdentity)
        #expect(throws: ScalarSamplingGeometryRefusal.rowLimitExceeded) {
            try value.samplingGeometry(maximumRowCount: 4)
        }
        #expect(throws: ScalarSamplingGeometryRefusal.invalidRowLimit) {
            try value.samplingGeometry(maximumRowCount: 0)
        }
    }

    @Test("zero angle does not lose fractional coordinates at a large output centre")
    func zeroPrecision() throws {
        let small = try viewport(aspect: 1)
        let base = try ScalarPlaneViewport(referenceGrid: small.referenceGrid,
            columns: 1_000_000_000_000_000, rows: 1)
        let value = try ScalarPlaneContinuousViewport(base: base, angleRadians: 0)
        let point = try FinitePoint2D(x: 0.03125, y: 0)
        #expect(try value.referencePosition(at: point) == base.referencePosition(at: point))
        #expect(try value.viewportPosition(for: point) == base.viewportPosition(for: point))
    }

    @Test("cancelled construction returns no sampling geometry")
    @MainActor func cancellation() async throws {
        let value = try ScalarPlaneContinuousViewport(base: viewport(aspect: 2), angleRadians: 0.4)
        let task = Task { @MainActor in
            return try value.samplingGeometry(maximumRowCount: 5)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func viewport(aspect: Double) throws -> ScalarPlaneViewport {
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 4, rows: 3, columnSpacing: 1, rowSpacing: 1)
        return try .init(referenceGrid: grid, columns: 7, rows: 5, magnification: 1.2,
            quarterTurn: .clockwise90, reflectColumns: true, displayPixelAspectRatio: aspect)
    }
}
