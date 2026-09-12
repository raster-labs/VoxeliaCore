// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

/// One original or derived field with an explicit world sampling map. The
/// creating layer chooses source applicability, scalar domain and reduction.
/// This request retains no display or anatomical policy.
public struct ScalarSamplingRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let geometry: ScalarSamplingGeometry
    public let depth: ScalarSamplingDepth
    public let interpolation: ScalarInterpolation
    public let values: ScalarSamplingValues
    public let reduction: ScalarSampleReduction
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0, geometry: ScalarSamplingGeometry,
                depth: ScalarSamplingDepth, interpolation: ScalarInterpolation,
                values: ScalarSamplingValues, reduction: ScalarSampleReduction) throws {
        try Task.checkCancellation()
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        try geometry.validate(depth: depth)
        self.field = field
        self.component = component
        self.geometry = geometry
        self.depth = depth
        self.interpolation = interpolation
        self.values = values
        self.reduction = reduction
        let domain: String
        switch geometry {
        case .plane: domain = "voxelia.imaging.grid-sampling-request.v1"
        case .rows: domain = "voxelia.imaging.row-sampling-request.v1"
        }
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain(domain))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        encoder.append(geometry.contentIdentity)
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
        try Task.checkCancellation()
        contentIdentity = encoder.finalize()
    }

    var resultDomain: String {
        switch geometry {
        case .plane: "voxelia.imaging.grid-sampling-result.v1"
        case .rows: "voxelia.imaging.row-sampling-result.v1"
        }
    }
}

/// Numerical output retains the actual world sampling geometry and source
/// identity. Unavailable samples are nil; coverage is not a background value.
public struct ScalarSamplingResult: Sendable {
    public let geometry: ScalarSamplingGeometry
    public let samples: [ScalarSample?]
    public let sourceFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest
    public let outputPayloadBytes: Int

    fileprivate init(request: ScalarSamplingRequest, samples: [ScalarSample?],
                     contentIdentity: VoxeliaDigest, outputPayloadBytes: Int) {
        geometry = request.geometry
        self.samples = samples
        sourceFieldIdentity = request.field.fieldIdentity
        requestIdentity = request.contentIdentity
        self.contentIdentity = contentIdentity
        self.outputPayloadBytes = outputPayloadBytes
    }
}

public enum ScalarSampling {
    /// Shared CPU numerical execution for planar and row geometry. The budget
    /// bounds new result payload and work, excluding already retained source and
    /// geometry. Checks both ceilings before allocating and cancellation during
    /// traversal. This is not a fallback presentation path.
    public static func execute(_ request: ScalarSamplingRequest,
                               budget: ScalarGridSamplingBudget) throws -> ScalarSamplingResult {
        try Task.checkCancellation()
        let (outputBytes, byteOverflow) = request.geometry.pixelCount.multipliedReportingOverflow(
            by: MemoryLayout<ScalarSample?>.stride)
        let (work, workOverflow) = request.geometry.pixelCount.multipliedReportingOverflow(by: request.depth.sampleCount)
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
        var output = [ScalarSample?](repeating: nil, count: request.geometry.pixelCount)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain(request.resultDomain))
        encoder.append(request.contentIdentity)
        for row in 0..<request.geometry.rows {
            for column in 0..<request.geometry.columns {
                try Task.checkCancellation()
                var reduced: Double?
                var coverageSum = 0.0
                for index in 0..<request.depth.sampleCount {
                    if index & 255 == 0 { try Task.checkCancellation() }
                    let point = try request.geometry.point(column: column, row: row,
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
                    output[column + row * request.geometry.columns] = sample
                    try encoder.append(sample.value)
                    try encoder.append(coverage)
                }
            }
        }
        try Task.checkCancellation()
        return ScalarSamplingResult(request: request, samples: output,
            contentIdentity: encoder.finalize(), outputPayloadBytes: outputBytes)
    }
}
