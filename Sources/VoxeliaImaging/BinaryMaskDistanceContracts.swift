// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum BinaryMaskDistanceRefusal: String, CaseIterable, Error, Sendable {
    case invalidBudget = "VOX-IMG-DIST-001"
    case budgetExceeded = "VOX-IMG-DIST-002"
    case noBackground = "VOX-IMG-DIST-003"
    case unrepresentableDistance = "VOX-IMG-DIST-004"
}

public struct BinaryMaskDistanceBudget: Hashable, Sendable {
    public let maximumVoxelCount: Int
    public let maximumOutputBytes: Int
    public let maximumWorkingBytes: Int
    public let maximumPredicateCount: Int

    public init(maximumVoxelCount: Int, maximumOutputBytes: Int,
                maximumWorkingBytes: Int, maximumPredicateCount: Int) throws {
        guard maximumVoxelCount > 0, maximumOutputBytes > 0,
              maximumWorkingBytes > 0, maximumPredicateCount > 0 else {
            throw BinaryMaskDistanceRefusal.invalidBudget
        }
        self.maximumVoxelCount = maximumVoxelCount
        self.maximumOutputBytes = maximumOutputBytes
        self.maximumWorkingBytes = maximumWorkingBytes
        self.maximumPredicateCount = maximumPredicateCount
    }
}

public struct BinaryMaskDistanceFootprint: Hashable, Sendable {
    /// Two output arrays: squared distances and nearest background flat indices.
    public let outputBytes: Int
    /// Two longest-axis integer arrays and conservative exact-predicate scratch.
    /// Payload admission excludes Array/allocator metadata, as with storage budgets.
    public let workingBytes: Int
    public let maximumPredicateCount: Int
}

/// Nearest in-grid background under sum((indexDelta * spacing)^2). Units are
/// the caller's spacing units squared. This metric is independent of the frame's
/// origin and orientation; it does not measure distance to an outside-grid wall.
/// Sites are selected by exact order of represented scales and integer indices;
/// the returned magnitudes are rounded binary64 values. Lowest flat index wins ties.
public struct BinaryMaskDistanceField: Sendable {
    public let geometry: VoxelCenterGeometry
    public let maskFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let squaredDistances: [Double]
    public let nearestBackgroundIndices: [Int]
    public let footprint: BinaryMaskDistanceFootprint
    public let predicateCount: Int
}
