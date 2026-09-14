// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public enum ScalarPlaneStatistics {
    public static func preflight(_ request: ScalarPlaneStatisticsRequest, budget: ScalarPlaneStatisticsBudget) throws
        -> ScalarPlaneStatisticsFootprint {
        try Task.checkCancellation()
        let count = request.grid.pixelCount
        let (tests, overflow) = count.multipliedReportingOverflow(by: request.region.boundaryTestCost)
        guard !overflow else { throw ScalarPlaneStatisticsError.workOverflow }
        guard count <= budget.maximumSampleCount, tests <= budget.maximumBoundaryTestCount else {
            throw ScalarPlaneStatisticsError.budgetExceeded
        }
        return .init(visitedSampleCount: count, maximumBoundaryTestCount: tests)
    }

    public static func execute(_ request: ScalarPlaneStatisticsRequest, budget: ScalarPlaneStatisticsBudget) throws
        -> ScalarPlaneStatisticsResult {
        let footprint = try preflight(request, budget: budget)
        let sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
        var accumulator = ScalarStatisticsAccumulator()
        var selected = 0, partial = 0
        var coverage = 0.0
        for row in 0..<request.grid.rows {
            for column in 0..<request.grid.columns {
                try Task.checkCancellation()
                guard try request.region.contains(.init(x: Double(column), y: Double(row))) else { continue }
                selected += 1
                let point = try request.grid.point(column: column, row: row)
                guard let sample = try sampler.sample(atWorldPoint: point,
                    interpolation: request.interpolation, values: request.values) else { continue }
                try accumulator.append(sample.value)
                if sample.coverage < 1 { partial += 1 }
                coverage += sample.coverage
            }
        }
        try Task.checkCancellation()
        return try .init(sourceFieldIdentity: request.field.fieldIdentity, requestIdentity: request.contentIdentity,
            footprint: footprint, selectedSampleCount: selected, unavailableSampleCount: selected - accumulator.count,
            partiallyCoveredSampleCount: partial, includedCoverage: coverage,
            regionExtendsBeyondGrid: request.region.minimum.x < 0 || request.region.minimum.y < 0
                || request.region.maximum.x > Double(request.grid.columns - 1)
                || request.region.maximum.y > Double(request.grid.rows - 1),
            statistics: accumulator.result())
    }
}
