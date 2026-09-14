// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaImaging
import VoxeliaSpatial

extension ParallelRenderCamera {
    /// Continuous ray-raster coordinates. Integer coordinates identify ray
    /// centres; outer pixel support starts at -0.5. Depth is projected away.
    public func rasterPosition(of point: FinitePoint3D) throws -> FinitePoint2D {
        let offset = try nearPlaneOrigin.displacement(to: point)
        return try FinitePoint2D(x: offset.dot(columnDirection.vector) / columnSpacing,
                                y: offset.dot(rowDirection.vector) / rowSpacing)
    }
}

public enum VoxelRegionFace: Int, CaseIterable, Hashable, Sendable {
    case minimumX, maximumX, minimumY, maximumY, minimumZ, maximumZ
    public var axis: Int { rawValue / 2 }
    public var isMaximum: Bool { rawValue % 2 == 1 }
}

public struct ProjectedVoxelRegionFace: Hashable, Sendable {
    public let face: VoxelRegionFace
    public let position: FinitePoint2D
    /// Raster displacement for one continuous voxel unit along the face axis.
    public let axisColumns: Double
    public let axisRows: Double

    /// Least-squares projection of raster input onto this face's axis. The
    /// caller supplies its visibility threshold. Unobservable directions return
    /// nil; no movement plane or minimum drag distance is inferred.
    public func voxelDelta(rasterColumns: Double, rasterRows: Double,
                           minimumSquaredProjection: Double) throws -> Double? {
        guard rasterColumns.isFinite, rasterRows.isFinite,
              minimumSquaredProjection.isFinite, minimumSquaredProjection >= 0 else {
            throw RenderingContractError.cameraArithmeticOverflow
        }
        let squared = axisColumns * axisColumns + axisRows * axisRows
        guard squared.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        guard squared > minimumSquaredProjection else { return nil }
        let result = (rasterColumns * axisColumns + rasterRows * axisRows) / squared
        guard result.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        return result
    }
}

/// Projection geometry only: no input recognition, rendering, active selection,
/// source samples or anatomical conventions. All positions are in the supplied
/// camera's continuous ray raster. A host maps that raster into its view space.
public struct VoxelRegionProjection: Hashable, Sendable {
    /// Eight corners indexed by high-axis bits: bit 0=x, bit 1=y, bit 2=z.
    public let corners: [FinitePoint2D]
    public let faces: [ProjectedVoxelRegionFace]

    public init(region: VoxelRegion3D, geometry: VoxelCenterGeometry, camera: ParallelRenderCamera) throws {
        try region.requireDimensions(geometry.dimensions)
        let lows = [region.minimum.x, region.minimum.y, region.minimum.z]
        let highs = [region.maximum.x, region.maximum.y, region.maximum.z]
        func project(_ values: [Double]) throws -> FinitePoint2D {
            let world = try geometry.indexToWorld.transform(FinitePoint3D(x: values[0], y: values[1], z: values[2]))
            return try camera.rasterPosition(of: world)
        }
        corners = try (0..<8).map { bits in
            try project((0..<3).map { axis in bits & (1 << axis) == 0 ? lows[axis] : highs[axis] })
        }
        faces = try VoxelRegionFace.allCases.map { face in
            var position = (0..<3).map { lows[$0] + (highs[$0] - lows[$0]) / 2 }
            position[face.axis] = face.isMaximum ? highs[face.axis] : lows[face.axis]
            var unit = [0.0, 0.0, 0.0]
            unit[face.axis] = 1
            let step = try geometry.indexToWorld.transform(FiniteVector3D(x: unit[0], y: unit[1], z: unit[2]))
            let columns = try step.dot(camera.columnDirection.vector) / camera.columnSpacing
            let rows = try step.dot(camera.rowDirection.vector) / camera.rowSpacing
            guard columns.isFinite, rows.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
            return try ProjectedVoxelRegionFace(face: face, position: project(position),
                                               axisColumns: columns, axisRows: rows)
        }
    }
}
