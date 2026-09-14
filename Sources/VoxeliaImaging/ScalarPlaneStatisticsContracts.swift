// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarPlaneStatisticsError: Error, Equatable, Sendable {
    case invalidRegion
    case nonFiniteGeometry
    case invalidBudget
    case workOverflow
    case budgetExceeded
}

public enum ScalarPlaneStatisticsRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidRegion"), row("002", "nonFiniteGeometry"),
        row("003", "invalidBudget"), row("004", "workOverflow"), row("005", "budgetExceeded"),
    ]
    public static func identity(for error: ScalarPlaneStatisticsError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidRegion: all[0]
        case .nonFiniteGeometry: all[1]
        case .invalidBudget: all[2]
        case .workOverflow: all[3]
        case .budgetExceeded: all[4]
        }
    }
    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-PSTAT-\(suffix)", severity: .safety,
            typeName: "ScalarPlaneStatisticsError", caseName: name)
    }
}

/// Equal-weight descriptive statistics of selected grid-centre samples on one
/// explicit plane. Reconstruction coverage is reported separately, not silently
/// converted into a weight, uncertainty or source-voxel count. No depth projection.
public struct ScalarPlaneStatisticsRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let grid: ScalarSamplingGrid
    public let region: PlanarSampleRegion
    public let interpolation: ScalarInterpolation
    public let values: ScalarSamplingValues
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0, grid: ScalarSamplingGrid,
                region: PlanarSampleRegion, interpolation: ScalarInterpolation, values: ScalarSamplingValues) throws {
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        self.field = field
        self.component = component
        self.grid = grid
        self.region = region
        self.interpolation = interpolation
        self.values = values
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.plane-statistics.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        encoder.append(grid.contentIdentity)
        encoder.append(region.contentIdentity)
        encoder.append(interpolation.rawValue)
        switch values {
        case .stored: encoder.append(UInt8(0))
        case .calibrated: encoder.append(UInt8(1))
        case .pipeline(let pipeline): encoder.append(UInt8(2)); encoder.append(pipeline.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}

/// Bounds both visited lattice centres and worst-case region-edge tests. Inputs
/// are borrowed; the operation creates no image, coordinate list or mask payload.
public struct ScalarPlaneStatisticsBudget: Hashable, Sendable {
    public let maximumSampleCount: Int
    public let maximumBoundaryTestCount: Int
    public init(maximumSampleCount: Int, maximumBoundaryTestCount: Int) throws {
        guard maximumSampleCount >= 0, maximumBoundaryTestCount >= 0 else {
            throw ScalarPlaneStatisticsError.invalidBudget
        }
        self.maximumSampleCount = maximumSampleCount
        self.maximumBoundaryTestCount = maximumBoundaryTestCount
    }
}

public struct ScalarPlaneStatisticsFootprint: Hashable, Sendable {
    public let visitedSampleCount: Int
    public let maximumBoundaryTestCount: Int
    public let additionalSamplePayloadBytes: Int = 0
}

public struct ScalarPlaneStatisticsResult: Hashable, Sendable {
    public let sourceFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let footprint: ScalarPlaneStatisticsFootprint
    public let selectedSampleCount: Int
    /// Selected grid centres with no sample: outside source support or excluded.
    public let unavailableSampleCount: Int
    public let partiallyCoveredSampleCount: Int
    /// Sum of included interpolation coverage, not a physical area or voxel count.
    public let includedCoverage: Double
    /// Geometric bounds extend beyond the closed lattice-centre domain.
    public let regionExtendsBeyondGrid: Bool
    public let statistics: ScalarSampleStatistics?
}
