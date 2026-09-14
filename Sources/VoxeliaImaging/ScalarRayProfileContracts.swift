// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// One column/row of an explicit sampling grid, traversed in increasing depth
/// index. The creating layer supplies the same grid/depth used by its projection;
/// this contract does not infer a camera, physical unit, slab or source domain.
public struct ScalarRayProfileRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let grid: ScalarSamplingGrid
    public let column: Int
    public let row: Int
    public let depth: ScalarSamplingDepth
    public let interpolation: ScalarInterpolation
    public let values: ScalarSamplingValues
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0, grid: ScalarSamplingGrid,
                column: Int, row: Int, depth: ScalarSamplingDepth,
                interpolation: ScalarInterpolation, values: ScalarSamplingValues) throws {
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        for offset in [depth.firstOffset, depth.lastOffset] {
            _ = try grid.point(column: column, row: row, depthOffset: offset)
        }
        self.field = field
        self.component = component
        self.grid = grid
        self.column = column
        self.row = row
        self.depth = depth
        self.interpolation = interpolation
        self.values = values
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.ray-profile-request.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        encoder.append(grid.contentIdentity)
        encoder.append(UInt64(column))
        encoder.append(UInt64(row))
        encoder.append(depth.contentIdentity)
        encoder.append(interpolation.rawValue)
        switch values {
        case .stored: encoder.append(UInt8(0))
        case .calibrated: encoder.append(UInt8(1))
        case .pipeline(let pipeline): encoder.append(UInt8(2)); encoder.append(pipeline.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}

public struct ScalarRayProfileFootprint: Hashable, Sendable {
    public let sampleCount: Int
    /// Result array elements only; excludes allocator bookkeeping, fixed result
    /// state and borrowed source storage. No coordinate or image staging array.
    public let outputPayloadBytes: Int
}

/// Numerical source samples, never display pixels. Nil preserves an unavailable
/// depth position (outside support or excluded), rather than collapsing the ray.
/// Extrema choose the first included sample in increasing depth order on ties;
/// that is not a claim about a continuous extremum or a visible composited surface.
public struct ScalarRayProfileResult: Hashable, Sendable {
    public let sourceFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest
    public let grid: ScalarSamplingGrid
    public let column: Int
    public let row: Int
    public let depth: ScalarSamplingDepth
    public let samples: [ScalarSample?]
    public let minimumIndex: Int?
    public let maximumIndex: Int?
    public let unavailableSampleCount: Int
    public let partiallyCoveredSampleCount: Int
    public let includedCoverage: Double
    /// Equal-weight statistics of included samples. Population spread is not
    /// measurement uncertainty; this mean is not the coverage-weighted projection.
    public let statistics: ScalarSampleStatistics?
    public let footprint: ScalarRayProfileFootprint

    public func point(at index: Int) throws -> FinitePoint3D {
        try grid.point(column: column, row: row, depthOffset: depth.offset(at: index))
    }
}
