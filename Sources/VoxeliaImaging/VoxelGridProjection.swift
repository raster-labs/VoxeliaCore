// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// Axis-aligned bounds in a projection frame's coordinates. Sample-centre
/// bounds may have zero extent; a voxel's physical support remains nonzero.
public struct VoxelGridProjectedBounds: Hashable, Sendable {
    public let minimum: FinitePoint3D
    public let maximum: FinitePoint3D
    public let extent: FiniteVector3D

    fileprivate init(center: FinitePoint3D, halfExtent: FiniteVector3D) throws {
        minimum = try center.adding(halfExtent.scaled(by: -1))
        maximum = try center.adding(halfExtent)
        extent = try minimum.displacement(to: maximum)
        for (half, span) in [(halfExtent.x, extent.x), (halfExtent.y, extent.y), (halfExtent.z, extent.z)] {
            guard half >= 0, half == 0 ? span == 0 : span > 0 else {
                throw ImagingContractError.arithmeticOverflow(field: .worldExtent)
            }
        }
    }
}

/// Projects the complete affine voxel box into a supplied Cartesian frame.
/// Centre bounds use indices 0...N-1; support bounds use -0.5...N-0.5. The
/// calculation uses the affine centre and absolute projected half-extents,
/// without allocating samples or enumerating source-dependent work.
///
/// This value supplies geometric bounds, not sample inclusion, visibility,
/// a selected plane, a rendering policy or source-storage authority.
public struct VoxelGridProjection: Hashable, Sendable {
    public let frame: CartesianFrame3D
    public let sampleCenters: VoxelGridProjectedBounds
    public let voxelSupport: VoxelGridProjectedBounds
    public let projectedToWorld: AffineTransform3D
    public let worldToProjected: AffineTransform3D
    public let contentIdentity: VoxeliaDigest

    public init(geometry: VoxelCenterGeometry, onto frame: CartesianFrame3D) throws {
        self.frame = frame
        projectedToWorld = try AffineTransform3D(rowMajor: [
            frame.xAxis.x, frame.yAxis.x, frame.zAxis.x, frame.origin.x,
            frame.xAxis.y, frame.yAxis.y, frame.zAxis.y, frame.origin.y,
            frame.xAxis.z, frame.yAxis.z, frame.zAxis.z, frame.origin.z,
            0, 0, 0, 1,
        ])
        worldToProjected = try projectedToWorld.inverted()
        let counts = try Self.exactCounts(geometry.dimensions)
        let steps = try [
            worldToProjected.transform(geometry.frame.xAxis.vector.scaled(by: geometry.spacing.x)),
            worldToProjected.transform(geometry.frame.yAxis.vector.scaled(by: geometry.spacing.y)),
            worldToProjected.transform(geometry.frame.zAxis.vector.scaled(by: geometry.spacing.z)),
        ]
        // Subtract origins before applying the inverse linear part. This avoids
        // cancelling separately transformed large absolute world coordinates.
        let displacement = try frame.origin.displacement(to: geometry.frame.origin)
        let offset = try worldToProjected.transform(displacement)
        var center = try FinitePoint3D(x: offset.x, y: offset.y, z: offset.z)
        for (count, step) in zip(counts, steps) {
            center = try center.adding(step.scaled(by: (count - 1) / 2))
        }
        sampleCenters = try VoxelGridProjectedBounds(center: center,
            halfExtent: Self.halfExtent(counts: counts.map { $0 - 1 }, steps: steps))
        voxelSupport = try VoxelGridProjectedBounds(center: center,
            halfExtent: Self.halfExtent(counts: counts, steps: steps))
        guard voxelSupport.extent.x > 0, voxelSupport.extent.y > 0, voxelSupport.extent.z > 0 else {
            throw ImagingContractError.arithmeticOverflow(field: .worldExtent)
        }
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.voxel-projection.v1"))
        for count in counts { try encoder.append(count) }
        for value in geometry.indexToWorld.rowMajor + projectedToWorld.rowMajor { try encoder.append(value) }
        for bounds in [sampleCenters, voxelSupport] {
            for value in [bounds.minimum.x, bounds.minimum.y, bounds.minimum.z,
                          bounds.maximum.x, bounds.maximum.y, bounds.maximum.z] { try encoder.append(value) }
        }
        contentIdentity = encoder.finalize()
    }

    private static func exactCounts(_ dimensions: VolumeDimensions) throws -> [Double] {
        try [dimensions.x, dimensions.y, dimensions.z].map { count in
            guard let value = Double(exactly: count), value - (value - 0.5) == 0.5 else {
                throw ImagingContractError.arithmeticOverflow(field: .worldExtent)
            }
            return value
        }
    }

    private static func halfExtent(counts: [Double], steps: [FiniteVector3D]) throws -> FiniteVector3D {
        var x = 0.0, y = 0.0, z = 0.0
        for (count, step) in zip(counts, steps) {
            x += abs(step.x) * (count / 2)
            y += abs(step.y) * (count / 2)
            z += abs(step.z) * (count / 2)
        }
        return try FiniteVector3D(x: x, y: y, z: z)
    }
}
