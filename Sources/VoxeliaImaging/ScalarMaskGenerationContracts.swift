// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarMaskGenerationError: Error, Equatable, Sendable {
    case invalidInterval
    case invalidTolerance
    case invalidBudget
    case budgetExceeded
    case frontierLimitExceeded
    case excludedSeed
}

public enum ScalarMaskGenerationRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidInterval"), row("002", "invalidTolerance"),
        row("003", "invalidBudget"), row("004", "budgetExceeded"),
        row("005", "frontierLimitExceeded"), row("006", "excludedSeed"),
    ]

    public static func identity(for error: ScalarMaskGenerationError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidInterval: all[0]
        case .invalidTolerance: all[1]
        case .invalidBudget: all[2]
        case .budgetExceeded: all[3]
        case .frontierLimitExceeded: all[4]
        case .excludedSeed: all[5]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-MGEN-\(suffix)", severity: .safety,
            typeName: "ScalarMaskGenerationError", caseName: name)
    }
}

/// Closed finite bounds; nil explicitly leaves that side unbounded.
/// Bounds apply in the request's numerical value domain, never display space.
public struct ScalarSelectionInterval: Hashable, Sendable {
    public let lowerBound: Double?
    public let upperBound: Double?

    public init(lowerBound: Double?, upperBound: Double?) throws {
        guard lowerBound?.isFinite != false, upperBound?.isFinite != false else {
            throw ScalarMaskGenerationError.invalidInterval
        }
        if let lowerBound, let upperBound, lowerBound > upperBound {
            throw ScalarMaskGenerationError.invalidInterval
        }
        self.lowerBound = lowerBound.map { $0 == 0 ? 0 : $0 }
        self.upperBound = upperBound.map { $0 == 0 ? 0 : $0 }
    }

    func contains(_ value: Double) -> Bool {
        value.isFinite && lowerBound.map { value >= $0 } != false && upperBound.map { value <= $0 } != false
    }
}

/// Integer voxel-centre indices. The request validates them against its field.
public struct VoxelSelectionSeed: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let z: Int
    public init(x: Int, y: Int, z: Int) { self.x = x; self.y = y; self.z = z }
}

public enum VoxelConnectivity: UInt8, Hashable, Sendable {
    case faces = 6, edges = 18, full = 26
}

public enum ScalarVoxelSelection: Hashable, Sendable {
    case threshold(ScalarSelectionInterval)
    case connectedThreshold(ScalarSelectionInterval, seed: VoxelSelectionSeed, connectivity: VoxelConnectivity)
    case seedTolerance(Double, seed: VoxelSelectionSeed, connectivity: VoxelConnectivity)

    var seed: VoxelSelectionSeed? {
        switch self {
        case .threshold: nil
        case .connectedThreshold(_, let seed, _), .seedTolerance(_, let seed, _): seed
        }
    }

    var connectivity: VoxelConnectivity? {
        switch self {
        case .threshold: nil
        case .connectedThreshold(_, _, let connectivity), .seedTolerance(_, _, let connectivity): connectivity
        }
    }
}

public struct ScalarMaskGenerationRequest: Sendable {
    public let field: ScalarImageField
    public let component: Int
    public let values: ScalarSamplingValues
    public let selection: ScalarVoxelSelection
    public let contentIdentity: VoxeliaDigest

    public init(field: ScalarImageField, component: Int = 0, values: ScalarSamplingValues,
                selection: ScalarVoxelSelection) throws {
        _ = try ScalarVolumeSampler(volume: field.volume, component: component)
        if let seed = selection.seed {
            _ = try field.volume.layout.byteOffset(x: seed.x, y: seed.y, z: seed.z, component: component)
        }
        if case .seedTolerance(let tolerance, _, _) = selection, !tolerance.isFinite || tolerance < 0 {
            throw ScalarMaskGenerationError.invalidTolerance
        }
        self.field = field
        self.component = component
        self.values = values
        self.selection = selection
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.scalar-mask-request.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(component))
        switch values {
        case .stored: encoder.append(UInt8(0))
        case .calibrated: encoder.append(UInt8(1))
        case .pipeline(let pipeline): encoder.append(UInt8(2)); encoder.append(pipeline.contentIdentity)
        }
        switch selection {
        case .threshold(let interval): encoder.append(UInt8(0)); try Self.append(interval, to: &encoder)
        case .connectedThreshold(let interval, _, _):
            encoder.append(UInt8(1)); try Self.append(interval, to: &encoder)
        case .seedTolerance(let tolerance, _, _): encoder.append(UInt8(2)); try encoder.append(tolerance)
        }
        if let seed = selection.seed, let connectivity = selection.connectivity {
            encoder.append(UInt64(seed.x)); encoder.append(UInt64(seed.y)); encoder.append(UInt64(seed.z))
            encoder.append(connectivity.rawValue)
        }
        contentIdentity = encoder.finalize()
    }

    private static func append(_ interval: ScalarSelectionInterval, to encoder: inout CanonicalDigestEncoder) throws {
        encoder.append(interval.lowerBound != nil)
        if let lower = interval.lowerBound { try encoder.append(lower) }
        encoder.append(interval.upperBound != nil)
        if let upper = interval.upperBound { try encoder.append(upper) }
    }
}

/// Payload limits exclude existing immutable input and allocator/framework overhead.
/// The frontier ceiling bounds simultaneously queued voxels, not selected voxels.
public struct ScalarMaskGenerationBudget: Hashable, Sendable {
    public let maximumVoxelCount: Int
    public let maximumOutputBytes: Int
    public let maximumWorkingBytes: Int
    public let maximumFrontierCount: Int

    public init(maximumVoxelCount: Int, maximumOutputBytes: Int,
                maximumWorkingBytes: Int, maximumFrontierCount: Int) throws {
        guard maximumVoxelCount >= 0, maximumOutputBytes >= 0,
              maximumWorkingBytes >= 0, maximumFrontierCount >= 0 else {
            throw ScalarMaskGenerationError.invalidBudget
        }
        self.maximumVoxelCount = maximumVoxelCount
        self.maximumOutputBytes = maximumOutputBytes
        self.maximumWorkingBytes = maximumWorkingBytes
        self.maximumFrontierCount = maximumFrontierCount
    }
}
