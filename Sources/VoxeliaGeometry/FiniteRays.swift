// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaGeometry supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaGeometry requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public struct FiniteRaySegment3D: Hashable, Sendable {
    public let start: FinitePoint3D
    public let direction: UnitVector3D
    public let length: Double

    public init(start: FinitePoint3D, direction: UnitVector3D, length: Double) throws {
        guard length.isFinite, length > 0 else {
            throw GeometryContractError.nonPositiveRayLength(length)
        }
        self.start = start
        self.direction = direction
        self.length = length
    }

    public func point(atDistance distance: Double) throws -> FinitePoint3D {
        guard distance.isFinite, distance >= 0, distance <= length else {
            throw GeometryContractError.distanceOutsideRay(distance: distance, length: length)
        }
        return try start.adding(direction.vector.scaled(by: distance))
    }
}

public struct ParallelRayBundle: Hashable, Sendable {
    public let rays: [FiniteRaySegment3D]
    public let direction: UnitVector3D

    public init(rays: [FiniteRaySegment3D]) throws {
        guard let first = rays.first else {
            throw GeometryContractError.emptyParallelRayBundle
        }
        for (index, ray) in rays.enumerated().dropFirst() where ray.direction != first.direction {
            throw GeometryContractError.rayDirectionMismatch(index: index)
        }
        self.rays = rays
        direction = first.direction
    }
}

public struct AxisAlignedBounds3D: Hashable, Sendable {
    public let minimum: FinitePoint3D
    public let maximum: FinitePoint3D

    public init(minimum: FinitePoint3D, maximum: FinitePoint3D) throws {
        for (axis, lower, upper) in [
            (GeometryAxis.x, minimum.x, maximum.x),
            (.y, minimum.y, maximum.y),
            (.z, minimum.z, maximum.z),
        ] where lower > upper {
            throw GeometryContractError.invertedBounds(axis: axis)
        }
        self.minimum = minimum
        self.maximum = maximum
    }

    public func contains(_ point: FinitePoint3D) -> Bool {
        point.x >= minimum.x && point.x <= maximum.x
            && point.y >= minimum.y && point.y <= maximum.y
            && point.z >= minimum.z && point.z <= maximum.z
    }
}
