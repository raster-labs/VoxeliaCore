// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Bounded plane-region population statistics", .serialized)
struct ScalarPlaneStatisticsTests {
    @Test("closed ellipse and polygon membership preserve geometric area independently of sampled count")
    func regions() throws {
        let ellipse = try PlanarSampleRegion.ellipse(center: .init(x: 2, y: 2), radiusColumn: 2, radiusRow: 1)
        #expect(ellipse.areaInGridUnits == 2 * .pi)
        for y in -1...5 {
            for x in -1...5 {
                let expected = (x - 2) * (x - 2) + 4 * (y - 2) * (y - 2) <= 4
                #expect(try ellipse.contains(.init(x: Double(x), y: Double(y))) == expected)
            }
        }
        let polygon = try region([(0, 0), (3, 0), (3, 1), (1, 1), (1, 3), (0, 3)])
        let reversed = try region([(0, 3), (1, 3), (1, 1), (3, 1), (3, 0), (0, 0)])
        #expect(polygon.areaInGridUnits == 5 && reversed.areaInGridUnits == 5)
        for y in 0...3 {
            for x in 0...3 {
                let point = try FinitePoint2D(x: Double(x), y: Double(y))
                #expect(try polygon.contains(point) == (x <= 1 || y <= 1))
                #expect(try reversed.contains(point) == polygon.contains(point))
            }
        }
        #expect(try !ellipse.contains(.init(x: Double.greatestFiniteMagnitude, y: 0)))
    }

    @Test("analytic source plane, rectangle and ellipse moments use existing scalar sampling")
    func sourcePlane() throws {
        let field = try field()
        let grid = try grid()
        let rectangle = try region([(0, 0), (2, 0), (2, 2), (0, 2)])
        let result = try execute(field, grid: grid, region: rectangle)
        #expect(result.selectedSampleCount == 9 && result.unavailableSampleCount == 0)
        #expect(result.includedCoverage == 9 && result.partiallyCoveredSampleCount == 0)
        #expect(result.statistics?.mean == 11 && result.statistics?.minimum == 0 && result.statistics?.maximum == 22)
        #expect(abs(try #require(result.statistics?.populationStandardDeviation) - (202.0 / 3).squareRoot()) < 1e-13)
        #expect(!result.regionExtendsBeyondGrid && result.footprint.additionalSamplePayloadBytes == 0)
        let circle = try PlanarSampleRegion.ellipse(center: .init(x: 1, y: 1), radiusColumn: 1, radiusRow: 1)
        let circular = try execute(field, grid: grid, region: circle)
        #expect(circular.selectedSampleCount == 5 && circular.statistics?.mean == 11)
        #expect(abs(try #require(circular.statistics?.populationStandardDeviation) - (202.0 / 5).squareRoot()) < 1e-13)
        let oversize = try region([(-1, -1), (4, -1), (4, 4), (-1, 4)])
        #expect(try execute(field, grid: grid, region: oversize).regionExtendsBeyondGrid)
        #expect(try field.volume.storage.byte(at: 8) == 22)
    }

    @Test("partial reconstruction, unavailable samples and empty selection remain distinct")
    func coverage() throws {
        let volume = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [10, 20, 30],
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20))
        let field = try ScalarImageField(sourceVolume: volume)
        let grid = try grid(columns: 5, rows: 1, origin: .init(x: -1, y: 0, z: 0), columnSpacing: 0.5)
        let selection = try region([(-1, -1), (6, -1), (6, 1), (-1, 1)])
        let result = try execute(field, grid: grid, region: selection)
        // Centres -1, -0.5, 0, 0.5, 1: unavailable, 10, 10, 10 with half coverage, excluded.
        #expect(result.selectedSampleCount == 5 && result.unavailableSampleCount == 2)
        #expect(result.partiallyCoveredSampleCount == 1 && result.includedCoverage == 2.5)
        #expect(result.statistics?.sampleCount == 3 && result.statistics?.mean == 10)
        let outside = try region([(20, 20), (21, 20), (21, 21), (20, 21)])
        let empty = try execute(field, grid: grid, region: outside)
        #expect(empty.selectedSampleCount == 0 && empty.unavailableSampleCount == 0 && empty.statistics == nil)
        let excludedGrid = try self.grid(columns: 1, rows: 1, origin: .init(x: 1, y: 0, z: 0))
        let excluded = try execute(field, grid: excludedGrid, region: selection)
        #expect(excluded.selectedSampleCount == 1 && excluded.unavailableSampleCount == 1 && excluded.statistics == nil)
    }

    @Test("affine value pipeline is applied once before equal-weight region statistics")
    func pipeline() throws {
        let field = try field()
        let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: field.volume.sourceIdentity),
            unit: nil, provenance: nil)
        let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .affine(.init(scale: -2, offset: 100)),
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let result = try execute(field, grid: grid(), region: region([(0, 0), (2, 0), (2, 2), (0, 2)]),
            values: .pipeline(pipeline))
        #expect(result.selectedSampleCount == 9 && result.unavailableSampleCount == 1)
        #expect(result.statistics?.sampleCount == 8 && result.statistics?.mean == 75.25)
        #expect(result.statistics?.minimum == 56 && result.statistics?.maximum == 98)
    }

    @Test("anisotropic rotated grids use supplied world geometry rather than source index assumptions")
    func worldGeometry() throws {
        let field = try field()
        let frame = try CartesianFrame3D(origin: .init(x: 2, y: 0, z: 0),
            xAxis: .init(x: 0, y: 1, z: 0), yAxis: .init(x: -1, y: 0, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 3, rows: 2, columnSpacing: 0.5, rowSpacing: 2)
        let result = try execute(field, grid: grid, region: region([(0, 0), (2, 0), (2, 1), (0, 1)]))
        // World coordinates give [2,7,12] then [0,5,10], independent of field storage rows.
        #expect(result.statistics?.sampleCount == 6 && result.statistics?.mean == 6)
        #expect(result.statistics?.minimum == 0 && result.statistics?.maximum == 12)
    }

    @Test("invalid geometry and complete-grid/edge budgets refuse before scanning")
    func admission() throws {
        for radius in [0, -1, Double.nan, Double.infinity] {
            #expect(throws: ScalarPlaneStatisticsError.invalidRegion) {
                try PlanarSampleRegion.ellipse(center: .zero, radiusColumn: radius, radiusRow: 1)
            }
        }
        #expect(throws: SpatialClippingError.invalidPolygon) {
            try region([(0, 0), (2, 2), (0, 2), (2, 0)])
        }
        #expect(throws: ScalarPlaneStatisticsError.invalidBudget) {
            try ScalarPlaneStatisticsBudget(maximumSampleCount: -1, maximumBoundaryTestCount: 100)
        }
        let request = try request()
        let footprint = try ScalarPlaneStatistics.preflight(request,
            budget: .init(maximumSampleCount: 9, maximumBoundaryTestCount: 36))
        #expect(footprint.visitedSampleCount == 9 && footprint.maximumBoundaryTestCount == 36)
        for (samples, edges) in [(8, 36), (9, 35)] {
            #expect(throws: ScalarPlaneStatisticsError.budgetExceeded) {
                try ScalarPlaneStatistics.execute(request,
                    budget: .init(maximumSampleCount: samples, maximumBoundaryTestCount: edges))
            }
        }
        let huge = try ScalarPlaneStatisticsRequest(field: request.field,
            grid: grid(columns: Int.max, rows: 1), region: request.region, interpolation: .nearest, values: .stored)
        #expect(throws: ScalarPlaneStatisticsError.workOverflow) {
            try ScalarPlaneStatistics.preflight(huge,
                budget: .init(maximumSampleCount: Int.max, maximumBoundaryTestCount: Int.max))
        }
    }

    @Test("request identities bind geometry, values and interpolation; results repeat exactly")
    func identity() throws {
        let request = try request()
        let budget = try ScalarPlaneStatisticsBudget(maximumSampleCount: 9, maximumBoundaryTestCount: 36)
        let result = try ScalarPlaneStatistics.execute(request, budget: budget)
        for _ in 0..<100 { #expect(try ScalarPlaneStatistics.execute(request, budget: budget) == result) }
        #expect(result.sourceFieldIdentity == request.field.fieldIdentity && result.requestIdentity == request.contentIdentity)
        let changed = try ScalarPlaneStatisticsRequest(field: request.field, grid: request.grid,
            region: request.region, interpolation: .nearest, values: .stored)
        #expect(changed.contentIdentity != request.contentIdentity)
        let larger = try ScalarPlaneStatisticsBudget(maximumSampleCount: 90, maximumBoundaryTestCount: 360)
        #expect(try ScalarPlaneStatistics.execute(request, budget: larger) == result)
    }

    @Test("cancelled work cannot publish a partial region result")
    func cancellation() async throws {
        let request = try request()
        let gate = PlaneStatisticsStartGate()
        let task = Task {
            await gate.wait()
            return try ScalarPlaneStatistics.execute(request,
                budget: .init(maximumSampleCount: 9, maximumBoundaryTestCount: 36))
        }
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func field() throws -> ScalarImageField {
        try .init(sourceVolume: PH03Fixture.volume(dimensions: (3, 3, 1), values: [0, 1, 2, 10, 11, 12, 20, 21, 22]))
    }
    private func region(_ points: [(Double, Double)]) throws -> PlanarSampleRegion {
        try .polygon(.init(vertices: points.map { try .init(x: $0.0, y: $0.1) },
            maximumVertexCount: 64, boundaryTolerance: 0))
    }
    private func grid(columns: Int = 3, rows: Int = 3, origin: FinitePoint3D? = nil,
                      columnSpacing: Double = 1) throws -> ScalarSamplingGrid {
        try .init(frame: .init(origin: origin ?? .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
            columns: columns, rows: rows, columnSpacing: columnSpacing, rowSpacing: 1)
    }
    private func request() throws -> ScalarPlaneStatisticsRequest {
        try .init(field: field(), grid: grid(), region: region([(0, 0), (2, 0), (2, 2), (0, 2)]),
            interpolation: .linear, values: .stored)
    }
    private func execute(_ field: ScalarImageField, grid: ScalarSamplingGrid, region: PlanarSampleRegion,
                         values: ScalarSamplingValues = .stored) throws -> ScalarPlaneStatisticsResult {
        try ScalarPlaneStatistics.execute(.init(field: field, grid: grid, region: region,
            interpolation: .linear, values: values), budget: .init(maximumSampleCount: 100, maximumBoundaryTestCount: 1000))
    }
}

private actor PlaneStatisticsStartGate {
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if ready { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() { ready = true; waiter?.resume(); waiter = nil }
}
