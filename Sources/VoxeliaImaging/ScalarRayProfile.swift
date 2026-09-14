// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarRayProfile {
    public static func preflight(_ request: ScalarRayProfileRequest, budget: ScalarGridSamplingBudget) throws
        -> ScalarRayProfileFootprint {
        try Task.checkCancellation()
        let count = request.depth.sampleCount
        let (bytes, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<ScalarSample?>.stride)
        guard !overflow else { throw ImagingContractError.samplingWorkOverflow }
        guard bytes <= budget.maximumOutputBytes else {
            throw ImagingContractError.samplingBudgetExceeded(field: .outputBytes,
                required: bytes, maximum: budget.maximumOutputBytes)
        }
        guard count <= budget.maximumSampleCount else {
            throw ImagingContractError.samplingBudgetExceeded(field: .sampleCount,
                required: count, maximum: budget.maximumSampleCount)
        }
        return .init(sampleCount: count, outputPayloadBytes: bytes)
    }

    /// Explicit bounded numerical analysis through the shared world sampler.
    /// Cancellation is checked before allocation, at every depth and before
    /// publication. No renderer is selected or used as a numerical fallback.
    public static func execute(_ request: ScalarRayProfileRequest, budget: ScalarGridSamplingBudget) throws
        -> ScalarRayProfileResult {
        let footprint = try preflight(request, budget: budget)
        let sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
        var samples = [ScalarSample?](repeating: nil, count: footprint.sampleCount)
        var minimumIndex: Int?, maximumIndex: Int?
        var minimum = Double.infinity, maximum = -Double.infinity
        var partial = 0
        var coverage = 0.0
        var accumulator = ScalarStatisticsAccumulator()
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.ray-profile-result.v1"))
        encoder.append(request.contentIdentity)
        for index in 0..<footprint.sampleCount {
            try Task.checkCancellation()
            let point = try request.grid.point(column: request.column, row: request.row,
                depthOffset: request.depth.offset(at: index))
            let sample = try sampler.sample(atWorldPoint: point,
                interpolation: request.interpolation, values: request.values)
            samples[index] = sample
            encoder.append(sample != nil)
            guard let sample else { continue }
            try encoder.append(sample.value)
            try encoder.append(sample.coverage)
            try accumulator.append(sample.value)
            if sample.value < minimum { minimum = sample.value; minimumIndex = index }
            if sample.value > maximum { maximum = sample.value; maximumIndex = index }
            if sample.coverage < 1 { partial += 1 }
            coverage += sample.coverage
        }
        let statistics = try accumulator.result()
        try Task.checkCancellation()
        return .init(sourceFieldIdentity: request.field.fieldIdentity, requestIdentity: request.contentIdentity,
            contentIdentity: encoder.finalize(), grid: request.grid, column: request.column, row: request.row,
            depth: request.depth, samples: samples, minimumIndex: minimumIndex, maximumIndex: maximumIndex,
            unavailableSampleCount: footprint.sampleCount - accumulator.count,
            partiallyCoveredSampleCount: partial, includedCoverage: coverage, statistics: statistics,
            footprint: footprint)
    }
}
