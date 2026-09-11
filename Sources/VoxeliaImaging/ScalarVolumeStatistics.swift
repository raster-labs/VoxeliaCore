// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

public enum ScalarVolumeStatistics {
    public static func preflight(_ request: ScalarVolumeStatisticsRequest, budget: ScalarVolumeStatisticsBudget) throws
        -> ScalarVolumeStatisticsFootprint {
        try Task.checkCancellation()
        let count = request.field.volume.geometry.dimensions.voxelCount
        guard count <= budget.maximumVoxelCount else { throw ScalarVolumeStatisticsError.budgetExceeded }
        return .init(visitedVoxelCount: count, maximumSampleReadCount: request.mask?.selectedVoxelCount ?? count)
    }

    public static func execute(_ request: ScalarVolumeStatisticsRequest, budget: ScalarVolumeStatisticsBudget) throws
        -> ScalarVolumeStatisticsResult {
        let footprint = try preflight(request, budget: budget)
        let sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
        let size = request.field.volume.geometry.dimensions
        var accumulator = ScalarStatisticsAccumulator()
        var visited = 0
        for z in 0..<size.z {
            for y in 0..<size.y {
                for x in 0..<size.x {
                    if visited.isMultiple(of: 4096) { try Task.checkCancellation() }
                    visited += 1
                    if let mask = request.mask, try !mask.contains(x: x, y: y, z: z) { continue }
                    guard let sample = try sampler.sampleVoxel(x: x, y: y, z: z, values: request.values) else { continue }
                    try accumulator.append(sample.value)
                }
            }
        }
        try Task.checkCancellation()
        return try .init(requestIdentity: request.contentIdentity, footprint: footprint,
            selectedVoxelCount: footprint.maximumSampleReadCount,
            excludedVoxelCount: footprint.maximumSampleReadCount - accumulator.count,
            statistics: accumulator.result())
    }
}

/// Welford's centred update with the second moment represented as scale² * sum.
/// Keeping differences in the original scale preserves small spread around a
/// large offset. Scaling the product avoids squaring huge finite differences.
/// Half-differences handle opposite extremes whose subtraction would overflow.
struct ScalarStatisticsAccumulator {
    private(set) var count = 0
    private var minimum = Double.infinity
    private var maximum = -Double.infinity
    private var mean = 0.0
    private var momentScale = 0.0
    private var momentSum = 0.0

    mutating func append(_ value: Double) throws {
        guard value.isFinite, count < Int.max else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
        let nextCount = count + 1
        if count == 0 {
            mean = value
        } else {
            let delta = value - mean
            let nextMean: Double
            if delta.isFinite {
                nextMean = mean + delta / Double(nextCount)
                try addProduct(delta, value - nextMean, multiplier: 1)
            } else {
                nextMean = mean * (Double(count) / Double(nextCount)) + value / Double(nextCount)
                try addProduct(value / 2 - mean / 2, value / 2 - nextMean / 2, multiplier: 4)
            }
            guard nextMean.isFinite else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
            mean = nextMean
        }
        count = nextCount
        minimum = min(minimum, value)
        maximum = max(maximum, value)
    }

    private mutating func addProduct(_ first: Double, _ second: Double, multiplier: Double) throws {
        guard first.isFinite, second.isFinite else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
        if first == 0 || second == 0 { return }
        guard first.sign == second.sign else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
        let scale = max(abs(first), abs(second))
        if scale > momentScale {
            let ratio = momentScale / scale
            momentSum *= ratio * ratio
            momentScale = scale
        }
        momentSum += (first / momentScale) * (second / momentScale) * multiplier
        guard momentSum.isFinite else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
    }

    func result() throws -> ScalarSampleStatistics? {
        guard count > 0 else { return nil }
        let deviation = momentScale * (momentSum / Double(count)).squareRoot()
        guard deviation.isFinite else { throw ScalarVolumeStatisticsError.nonFiniteArithmetic }
        return .init(sampleCount: count, minimum: minimum == 0 ? 0 : minimum, maximum: maximum == 0 ? 0 : maximum,
            mean: mean == 0 ? 0 : mean, populationStandardDeviation: deviation == 0 ? 0 : deviation)
    }
}
