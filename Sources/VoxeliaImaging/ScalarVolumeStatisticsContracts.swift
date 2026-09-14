// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarVolumeStatisticsError: Error, Equatable, Sendable {
    case invalidBudget
    case budgetExceeded
    case maskGeometryMismatch
    case nonFiniteArithmetic
}

public enum ScalarVolumeStatisticsRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidBudget"), row("002", "budgetExceeded"),
        row("003", "maskGeometryMismatch"), row("004", "nonFiniteArithmetic"),
    ]

    public static func identity(for error: ScalarVolumeStatisticsError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidBudget: all[0]
        case .budgetExceeded: all[1]
        case .maskGeometryMismatch: all[2]
        case .nonFiniteArithmetic: all[3]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-STAT-\(suffix)", severity: .safety,
            typeName: "ScalarVolumeStatisticsError", caseName: name)
    }
}

/// Exact voxel-centre population statistics in an explicitly selected numerical
/// domain. The optional mask selects locations independently of source exclusion.
/// Core validates complete geometry; outward layers own source applicability.
public struct ScalarVolumeStatisticsRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let values: ScalarSamplingValues
    public let mask: BinaryVoxelMask?
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0,
                values: ScalarSamplingValues, mask: BinaryVoxelMask? = nil) throws {
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        if let mask, mask.geometry != field.volume.geometry {
            throw ScalarVolumeStatisticsError.maskGeometryMismatch
        }
        self.field = field
        self.component = component
        self.values = values
        self.mask = mask
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.scalar-statistics.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        switch values {
        case .stored: encoder.append(UInt8(0))
        case .calibrated: encoder.append(UInt8(1))
        case .pipeline(let pipeline): encoder.append(UInt8(2)); encoder.append(pipeline.contentIdentity)
        }
        encoder.append(mask != nil)
        if let mask { encoder.append(mask.fieldIdentity) }
        contentIdentity = encoder.finalize()
    }
}

/// Bounds total visited grid locations, including locations outside the mask.
/// There is no per-voxel output or scratch allocation; inputs are borrowed.
public struct ScalarVolumeStatisticsBudget: Hashable, Sendable {
    public let maximumVoxelCount: Int
    public init(maximumVoxelCount: Int) throws {
        guard maximumVoxelCount >= 0 else { throw ScalarVolumeStatisticsError.invalidBudget }
        self.maximumVoxelCount = maximumVoxelCount
    }
}

public struct ScalarVolumeStatisticsFootprint: Hashable, Sendable {
    public let visitedVoxelCount: Int
    public let maximumSampleReadCount: Int
    /// Sample payload only, not fixed scalar state, retained input or process footprint.
    public let additionalSamplePayloadBytes: Int = 0
}

/// Descriptive population spread, not uncertainty of a measurement or its mean.
/// Results follow deterministic increasing x, then y, then z sample order.
public struct ScalarSampleStatistics: Hashable, Sendable {
    public let sampleCount: Int
    public let minimum: Double
    public let maximum: Double
    public let mean: Double
    public let populationStandardDeviation: Double
}

public struct ScalarVolumeStatisticsResult: Hashable, Sendable {
    public let requestIdentity: VoxeliaDigest
    public let footprint: ScalarVolumeStatisticsFootprint
    public let selectedVoxelCount: Int
    public let excludedVoxelCount: Int
    /// Nil when no selected location has an included numerical value. Counts
    /// still distinguish an empty selection from a wholly excluded selection.
    public let statistics: ScalarSampleStatistics?
}
