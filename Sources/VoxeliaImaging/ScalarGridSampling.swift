// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

/// Explicit numerical sampling request. The creating layer chooses source or
/// derived-field applicability and supplies frame, transform and reduction.
/// This operation performs no display mapping, camera inference or rescaling.
public struct ScalarGridSamplingRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let grid: ScalarSamplingGrid
    public let depth: ScalarSamplingDepth
    public let interpolation: ScalarInterpolation
    public let values: ScalarSamplingValues
    public let reduction: ScalarSampleReduction
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0, grid: ScalarSamplingGrid,
                depth: ScalarSamplingDepth, interpolation: ScalarInterpolation,
                values: ScalarSamplingValues, reduction: ScalarSampleReduction) throws {
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        for column in [0, grid.columns - 1] {
            for row in [0, grid.rows - 1] {
                for offset in [depth.firstOffset, depth.lastOffset] {
                    _ = try grid.point(column: column, row: row, depthOffset: offset)
                }
            }
        }
        self.field = field
        self.component = component
        self.grid = grid
        self.depth = depth
        self.interpolation = interpolation
        self.values = values
        self.reduction = reduction
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.grid-sampling-request.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        encoder.append(grid.contentIdentity)
        encoder.append(depth.contentIdentity)
        encoder.append(interpolation.rawValue)
        encoder.append(reduction.rawValue)
        switch values {
        case .stored: encoder.append(UInt8(0))
        case .calibrated: encoder.append(UInt8(1))
        case .pipeline(let pipeline):
            encoder.append(UInt8(2))
            encoder.append(pipeline.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}

/// Derived numerical output, never an original native field. Missing output
/// remains nil rather than a fabricated background value. Coverage is the mean
/// included coverage over all requested depth samples for every reduction.
public struct ScalarGridSamplingResult: Sendable {
    public let grid: ScalarSamplingGrid
    public let samples: [ScalarSample?]
    public let sourceFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest
    public let outputPayloadBytes: Int

    fileprivate init(request: ScalarGridSamplingRequest, samples: [ScalarSample?],
                     contentIdentity: VoxeliaDigest, outputPayloadBytes: Int) {
        grid = request.grid
        self.samples = samples
        sourceFieldIdentity = request.field.fieldIdentity
        requestIdentity = request.contentIdentity
        self.contentIdentity = contentIdentity
        self.outputPayloadBytes = outputPayloadBytes
    }
}

public enum ScalarGridSampling {
    /// Deterministic CPU numerical execution through the shared Imaging
    /// sampler. It is an explicit operation, never a fallback presentation path.
    /// Checks allocation/work ceilings before output allocation and checks
    /// cancellation at entry, each output and at most every 256 depth samples.
    public static func execute(_ request: ScalarGridSamplingRequest,
                               budget: ScalarGridSamplingBudget) throws -> ScalarGridSamplingResult {
        try Task.checkCancellation()
        let (outputBytes, byteOverflow) = request.grid.pixelCount.multipliedReportingOverflow(
            by: MemoryLayout<ScalarSample?>.stride)
        let (work, workOverflow) = request.grid.pixelCount.multipliedReportingOverflow(by: request.depth.sampleCount)
        guard !byteOverflow, !workOverflow else { throw ImagingContractError.samplingWorkOverflow }
        guard outputBytes <= budget.maximumOutputBytes else {
            throw ImagingContractError.samplingBudgetExceeded(field: .outputBytes,
                required: outputBytes, maximum: budget.maximumOutputBytes)
        }
        guard work <= budget.maximumSampleCount else {
            throw ImagingContractError.samplingBudgetExceeded(field: .sampleCount,
                required: work, maximum: budget.maximumSampleCount)
        }
        let sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
        var output = [ScalarSample?](repeating: nil, count: request.grid.pixelCount)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.grid-sampling-result.v1"))
        encoder.append(request.contentIdentity)
        for row in 0..<request.grid.rows {
            for column in 0..<request.grid.columns {
                try Task.checkCancellation()
                var reduced: Double?
                var coverageSum = 0.0
                for index in 0..<request.depth.sampleCount {
                    if index & 255 == 0 { try Task.checkCancellation() }
                    let point = try request.grid.point(column: column, row: row,
                                                       depthOffset: request.depth.offset(at: index))
                    guard let sample = try sampler.sample(atWorldPoint: point,
                        interpolation: request.interpolation, values: request.values) else { continue }
                    let weight = coverageSum + sample.coverage
                    if let previous = reduced {
                        switch request.reduction {
                        case .maximum: reduced = max(previous, sample.value)
                        case .minimum: reduced = min(previous, sample.value)
                        case .mean:
                            reduced = previous * (coverageSum / weight) + sample.value * (sample.coverage / weight)
                        }
                    } else {
                        reduced = sample.value
                    }
                    coverageSum = weight
                }
                encoder.append(reduced != nil)
                if let value = reduced {
                    guard value.isFinite else { throw ImagingContractError.nonFiniteSampleValue }
                    let coverage = min(max(coverageSum / Double(request.depth.sampleCount), 0), 1)
                    let sample = ScalarSample(value: value, coverage: coverage)
                    output[column + row * request.grid.columns] = sample
                    try encoder.append(sample.value)
                    try encoder.append(coverage)
                }
            }
        }
        try Task.checkCancellation()
        return ScalarGridSamplingResult(request: request, samples: output,
            contentIdentity: encoder.finalize(), outputPayloadBytes: outputBytes)
    }
}
