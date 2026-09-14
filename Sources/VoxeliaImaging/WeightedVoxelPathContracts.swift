// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum WeightedVoxelPathRefusal: String, CaseIterable, Error, Sendable {
    case invalidBudget = "VOX-IMG-PATH-001"
    case budgetExceeded = "VOX-IMG-PATH-002"
    case mismatchedDistanceField = "VOX-IMG-PATH-003"
    case invalidPreference = "VOX-IMG-PATH-004"
    case excludedSeed = "VOX-IMG-PATH-005"
    case noPath = "VOX-IMG-PATH-006"
    case frontierLimitExceeded = "VOX-IMG-PATH-007"
    case pathLimitExceeded = "VOX-IMG-PATH-008"
    case unrepresentableCost = "VOX-IMG-PATH-009"
}

/// Directed edges use spacing-weighted step length multiplied by
/// 1 + preference * max(0, (maximumRadius - destinationRadius) / maximumRadius).
/// Radius is sqrt of the matching field's rounded squared distance. Core assigns
/// no domain meaning or default preference. Costs use represented binary64
/// arithmetic; no exact-real shortest-path claim is made. Cost ties settle the
/// lowest flat index first, and only strictly lower cost replaces a predecessor.
public struct WeightedVoxelPathRequest: Sendable {
    public let mask: BinaryVoxelMask
    public let distanceField: BinaryMaskDistanceField
    public let start: VoxelSelectionSeed
    public let end: VoxelSelectionSeed
    public let connectivity: VoxelConnectivity
    public let distancePreference: Double
    public let contentIdentity: VoxeliaDigest

    public init(mask: BinaryVoxelMask, distanceField: BinaryMaskDistanceField,
                start: VoxelSelectionSeed, end: VoxelSelectionSeed,
                connectivity: VoxelConnectivity, distancePreference: Double) throws {
        try Task.checkCancellation()
        guard distanceField.maskFieldIdentity == mask.fieldIdentity,
              distanceField.geometry == mask.geometry,
              distanceField.squaredDistances.count == mask.geometry.dimensions.voxelCount,
              distanceField.nearestBackgroundIndices.count == mask.geometry.dimensions.voxelCount else {
            throw WeightedVoxelPathRefusal.mismatchedDistanceField
        }
        guard distancePreference.isFinite, distancePreference >= 0 else {
            throw WeightedVoxelPathRefusal.invalidPreference
        }
        let size = mask.geometry.dimensions
        for seed in [start, end] {
            guard seed.x >= 0, seed.x < size.x, seed.y >= 0, seed.y < size.y,
                  seed.z >= 0, seed.z < size.z else { throw WeightedVoxelPathRefusal.excludedSeed }
            guard try mask.contains(x: seed.x, y: seed.y, z: seed.z) else {
                throw WeightedVoxelPathRefusal.excludedSeed
            }
        }
        self.mask = mask; self.distanceField = distanceField
        self.start = start; self.end = end; self.connectivity = connectivity
        self.distancePreference = distancePreference == 0 ? 0 : distancePreference
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.weighted-voxel-path.v1"))
        encoder.append(mask.fieldIdentity); encoder.append(distanceField.requestIdentity)
        for seed in [start, end] {
            encoder.append(UInt64(seed.x)); encoder.append(UInt64(seed.y)); encoder.append(UInt64(seed.z))
        }
        encoder.append(connectivity.rawValue); try encoder.append(self.distancePreference)
        contentIdentity = encoder.finalize()
    }
}

/// Payload excludes immutable inputs and allocator/container metadata. Work is
/// admitted for the entire grid, even if traversal can stop earlier. Frontier
/// and output capacities may be lower; exhaustion refuses without partial output.
public struct WeightedVoxelPathBudget: Hashable, Sendable {
    public let maximumVoxelCount: Int
    public let maximumOutputBytes: Int
    public let maximumWorkingBytes: Int
    public let maximumFrontierCount: Int
    public let maximumPathCount: Int
    public let maximumNeighborCount: Int
    public let maximumHeapComparisonCount: Int

    public init(maximumVoxelCount: Int, maximumOutputBytes: Int, maximumWorkingBytes: Int,
                maximumFrontierCount: Int, maximumPathCount: Int, maximumNeighborCount: Int,
                maximumHeapComparisonCount: Int) throws {
        guard maximumVoxelCount > 0, maximumOutputBytes > 0, maximumWorkingBytes > 0,
              maximumFrontierCount > 0, maximumPathCount > 0, maximumNeighborCount > 0,
              maximumHeapComparisonCount > 0 else { throw WeightedVoxelPathRefusal.invalidBudget }
        self.maximumVoxelCount = maximumVoxelCount; self.maximumOutputBytes = maximumOutputBytes
        self.maximumWorkingBytes = maximumWorkingBytes; self.maximumFrontierCount = maximumFrontierCount
        self.maximumPathCount = maximumPathCount; self.maximumNeighborCount = maximumNeighborCount
        self.maximumHeapComparisonCount = maximumHeapComparisonCount
    }
}

public struct WeightedVoxelPathFootprint: Hashable, Sendable {
    public let outputBytes: Int
    public let workingBytes: Int
    public let frontierCapacity: Int
    public let pathCapacity: Int
    public let maximumNeighborCount: Int
    public let maximumHeapComparisonCount: Int
}

/// Endpoint-inclusive integer centres, with no smoothing or world-unit meaning.
/// Identical seeds return one point. Budget ceilings do not affect request identity.
public struct WeightedVoxelPath: Sendable {
    public let geometry: VoxelCenterGeometry
    public let maskFieldIdentity: VoxeliaDigest
    public let distanceFieldIdentity: VoxeliaDigest
    public let requestIdentity: VoxeliaDigest
    public let indices: [VoxelSelectionSeed]
    public let totalCost: Double
    public let footprint: WeightedVoxelPathFootprint
    public let neighborCount: Int
    public let heapComparisonCount: Int
    public let peakFrontierCount: Int
}
