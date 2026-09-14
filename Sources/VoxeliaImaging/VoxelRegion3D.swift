// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

public enum VoxelRegionError: Error, Equatable, Sendable {
    case invalidBounds
    case dimensionsMismatch
}

/// A closed, nonempty rectangular region in continuous voxel coordinates.
/// The complete support is -0.5...N-0.5 on each axis, including singleton axes.
/// This value selects reconstruction positions; it never changes source samples,
/// calibration, interpolation neighbours, gradients or measurement authority.
public struct VoxelRegion3D: Hashable, Sendable {
    public let dimensions: VolumeDimensions
    public let minimum: FinitePoint3D
    public let maximum: FinitePoint3D
    public let contentIdentity: VoxeliaDigest

    public init(dimensions: VolumeDimensions, minimum: FinitePoint3D, maximum: FinitePoint3D) throws {
        for (count, low, high) in [(dimensions.x, minimum.x, maximum.x),
                                  (dimensions.y, minimum.y, maximum.y),
                                  (dimensions.z, minimum.z, maximum.z)] {
            guard let size = Double(exactly: count), size - (size - 0.5) == 0.5,
                  low >= -0.5, high <= size - 0.5, low < high else {
                throw VoxelRegionError.invalidBounds
            }
        }
        self.dimensions = dimensions
        self.minimum = minimum
        self.maximum = maximum
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.voxel-region.v1"))
        for count in [dimensions.x, dimensions.y, dimensions.z] { encoder.append(UInt64(count)) }
        for value in [minimum.x, minimum.y, minimum.z, maximum.x, maximum.y, maximum.z] {
            try encoder.append(value)
        }
        contentIdentity = encoder.finalize()
    }

    public static func fullSupport(of dimensions: VolumeDimensions) throws -> Self {
        try Self(dimensions: dimensions, minimum: FinitePoint3D(x: -0.5, y: -0.5, z: -0.5),
                 maximum: FinitePoint3D(x: Double(dimensions.x) - 0.5,
                                        y: Double(dimensions.y) - 0.5, z: Double(dimensions.z) - 0.5))
    }

    public func requireDimensions(_ dimensions: VolumeDimensions) throws {
        guard self.dimensions == dimensions else { throw VoxelRegionError.dimensionsMismatch }
    }

    public func contains(_ position: FinitePoint3D) -> Bool {
        position.x >= minimum.x && position.x <= maximum.x
            && position.y >= minimum.y && position.y <= maximum.y
            && position.z >= minimum.z && position.z <= maximum.z
    }
}
