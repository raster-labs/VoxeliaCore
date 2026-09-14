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
    /// Shared numerical request; the plane API is a compatibility view.
    public let samplingRequest: ScalarSamplingRequest

    public init(field: ScalarImageField, component: Int = 0, grid: ScalarSamplingGrid,
                depth: ScalarSamplingDepth, interpolation: ScalarInterpolation,
                values: ScalarSamplingValues, reduction: ScalarSampleReduction) throws {
        samplingRequest = try ScalarSamplingRequest(field: field, component: component,
            geometry: .plane(grid), depth: depth, interpolation: interpolation,
            values: values, reduction: reduction)
        self.field = field
        self.component = component
        self.grid = grid
        self.depth = depth
        self.interpolation = interpolation
        self.values = values
        self.reduction = reduction
        contentIdentity = samplingRequest.contentIdentity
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
        let result = try ScalarSampling.execute(request.samplingRequest, budget: budget)
        return ScalarGridSamplingResult(request: request, samples: result.samples,
            contentIdentity: result.contentIdentity, outputPayloadBytes: result.outputPayloadBytes)
    }
}
