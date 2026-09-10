// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial
import VoxeliaStorage

/// Categorical reconstruction has exactly one rule: nearest neighbour with
/// halfway ties toward increasing index. Physical support is half-open; outside
/// returns nil, which is distinct from a valid identifier equal to zero.
public struct CategoricalVolumeSampler: Sendable {
    public let volume: CategoricalLabelVolume
    private let projection: VoxelCoordinateProjection

    public init(volume: CategoricalLabelVolume) throws {
        self.volume = volume
        projection = try VoxelCoordinateProjection(geometry: volume.geometry)
    }

    public func label(atWorldPoint point: FinitePoint3D) throws -> UInt32? {
        let index = try projection.indexPosition(of: point)
        guard let nearest = try CategoricalNearestVoxel.index(index, in: volume.layout.dimensions) else { return nil }
        return try volume.label(x: nearest.x, y: nearest.y, z: nearest.z)
    }
}

/// Explicit numerical plane evaluation on the existing Core sampling geometry.
/// It performs no scalar interpolation, slab reduction or display compositing.
public struct CategoricalPlaneSamplingRequest: Sendable {
    public let field: CategoricalLabelVolume
    public let grid: ScalarSamplingGrid
    public let depthOffset: Double
    public let contentIdentity: VoxeliaDigest

    public init(field: CategoricalLabelVolume, grid: ScalarSamplingGrid, depthOffset: Double = 0) throws {
        for column in [0, grid.columns - 1] {
            for row in [0, grid.rows - 1] { _ = try grid.point(column: column, row: row, depthOffset: depthOffset) }
        }
        self.field = field
        self.grid = grid
        self.depthOffset = depthOffset
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.categorical-plane-request.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(grid.contentIdentity)
        try encoder.append(depthOffset)
        contentIdentity = encoder.finalize()
    }
}

public struct CategoricalPlaneSamplingResult: Sendable {
    public let labels: [UInt32?]
    public let requestIdentity: VoxeliaDigest
    public let sourceFieldIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest
    /// Result-array payload only, excluding source storage and allocator metadata.
    public let outputPayloadBytes: Int
    fileprivate init(labels: [UInt32?], request: CategoricalPlaneSamplingRequest,
                     contentIdentity: VoxeliaDigest, outputPayloadBytes: Int) {
        self.labels = labels
        requestIdentity = request.contentIdentity
        sourceFieldIdentity = request.field.fieldIdentity
        self.contentIdentity = contentIdentity
        self.outputPayloadBytes = outputPayloadBytes
    }
}

public enum CategoricalPlaneSampling {
    public static func evaluate(_ request: CategoricalPlaneSamplingRequest,
                                budget: ByteStorageBudget, maximumSampleCount: Int) throws -> CategoricalPlaneSamplingResult {
        try Task.checkCancellation()
        guard maximumSampleCount >= 0 else { throw ImagingContractError.invalidSamplingBudget }
        guard request.grid.pixelCount <= maximumSampleCount else {
            throw ImagingContractError.samplingBudgetExceeded(field: .sampleCount,
                required: request.grid.pixelCount, maximum: maximumSampleCount)
        }
        let (bytes, overflow) = request.grid.pixelCount.multipliedReportingOverflow(by: MemoryLayout<UInt32?>.stride)
        guard !overflow else { throw ImagingContractError.samplingWorkOverflow }
        guard bytes <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: bytes, maximum: budget.maximumBytes)
        }
        let sampler = try CategoricalVolumeSampler(volume: request.field)
        var output = [UInt32?](repeating: nil, count: request.grid.pixelCount)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.categorical-plane-result.v1"))
        encoder.append(request.contentIdentity)
        for row in 0..<request.grid.rows {
            for column in 0..<request.grid.columns {
                let index = row * request.grid.columns + column
                if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                let value = try sampler.label(atWorldPoint: request.grid.point(column: column, row: row,
                                                                               depthOffset: request.depthOffset))
                output[index] = value
                encoder.append(value != nil)
                if let value { encoder.append(UInt64(value)) }
            }
        }
        try Task.checkCancellation()
        return CategoricalPlaneSamplingResult(labels: output, request: request,
            contentIdentity: encoder.finalize(), outputPayloadBytes: bytes)
    }
}


/// Packed membership uses the same geometry and nearest rule as label fields.
public struct BinaryVoxelMaskSampler: Sendable {
    public let mask: BinaryVoxelMask
    private let projection: VoxelCoordinateProjection
    public init(mask: BinaryVoxelMask) throws {
        self.mask = mask
        projection = try VoxelCoordinateProjection(geometry: mask.geometry)
    }
    public func contains(atWorldPoint point: FinitePoint3D) throws -> Bool? {
        let position = try projection.indexPosition(of: point)
        guard let nearest = try CategoricalNearestVoxel.index(position, in: mask.geometry.dimensions) else { return nil }
        return try mask.contains(x: nearest.x, y: nearest.y, z: nearest.z)
    }
}

private enum CategoricalNearestVoxel {
    static func index(_ index: FinitePoint3D, in size: VolumeDimensions) throws -> (x: Int, y: Int, z: Int)? {
        guard index.x >= -0.5, index.x < Double(size.x) - 0.5,
              index.y >= -0.5, index.y < Double(size.y) - 0.5,
              index.z >= -0.5, index.z < Double(size.z) - 0.5 else { return nil }
        guard let x = Int(exactly: max(0, index.x).rounded(.toNearestOrAwayFromZero)),
              let y = Int(exactly: max(0, index.y).rounded(.toNearestOrAwayFromZero)),
              let z = Int(exactly: max(0, index.z).rounded(.toNearestOrAwayFromZero)) else {
            throw ImagingContractError.samplingWorkOverflow
        }
        return (x, y, z)
    }
}
