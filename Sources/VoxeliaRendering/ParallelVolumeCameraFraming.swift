// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaImaging
import VoxeliaSpatial

/// Fits the complete physical support of an affine voxel grid. Axis selection,
/// padding and source applicability belong to the caller; distances share the
/// geometry's units. Uses the existing voxel projection and parallel camera.
public struct ParallelVolumeCameraFraming: Hashable, Sendable {
    public let geometry: VoxelCenterGeometry
    public let paddingFraction: Double
    /// Direction-independent upper bound for the padded ray depth.
    public let maximumDepth: Double

    public init(geometry: VoxelCenterGeometry, paddingFraction: Double) throws {
        guard paddingFraction.isFinite, paddingFraction >= 0 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        self.geometry = geometry
        self.paddingFraction = paddingFraction
        maximumDepth = try Self.checked {
            let support = try VoxelGridProjection(geometry: geometry, onto: geometry.frame).voxelSupport
            let depth = try support.extent.magnitude() * (1 + 2 * paddingFraction)
            guard depth.isFinite, depth > 0 else { throw RenderingContractError.cameraArithmeticOverflow }
            return depth
        }
    }

    /// Fits square raster pixels around full voxel support. The supplied column
    /// and view must be orthogonal; the row completes their right-handed frame.
    public func camera(
        columnDirection: UnitVector3D, viewDirection: UnitVector3D, viewport: RenderViewport
    ) throws -> ParallelRenderCamera {
        try Self.checked {
            let row = try viewDirection.vector.cross(columnDirection.vector).normalized()
            let frame = try CartesianFrame3D(origin: geometry.frame.origin, xAxis: columnDirection,
                yAxis: row, zAxis: viewDirection)
            let projection = try VoxelGridProjection(geometry: geometry, onto: frame)
            let bounds = projection.voxelSupport
            let multiplier = 1 + 2 * paddingFraction
            let height = max(bounds.extent.y, bounds.extent.x * Double(viewport.rows) / Double(viewport.columns))
                * multiplier
            let near = try FinitePoint3D(x: bounds.minimum.x + bounds.extent.x * 0.5,
                y: bounds.minimum.y + bounds.extent.y * 0.5,
                z: bounds.minimum.z - bounds.extent.z * paddingFraction)
            let nearWorld = try projection.projectedToWorld.transform(near)
            let farWorld = try nearWorld.adding(viewDirection.vector.scaled(by: bounds.extent.z * multiplier))
            return try ParallelRenderCamera(nearPlaneCenter: nearWorld, farPlaneCenter: farWorld,
                up: row.vector.scaled(by: -1), verticalExtent: height, viewport: viewport)
        }
    }

    /// Changes only the ray interval along the existing view direction. Raster
    /// spacing, axes and lateral placement (including any pan) are preserved.
    public func refittingDepth(of camera: ParallelRenderCamera) throws -> ParallelRenderCamera {
        try Self.checked {
            let frame = try CartesianFrame3D(origin: camera.nearPlaneOrigin, xAxis: camera.columnDirection,
                yAxis: camera.rowDirection, zAxis: camera.viewDirection)
            let support = try VoxelGridProjection(geometry: geometry, onto: frame).voxelSupport
            let shift = support.minimum.z - support.extent.z * paddingFraction
            let origin = try camera.nearPlaneOrigin.adding(camera.viewDirection.vector.scaled(by: shift))
            return try ParallelRenderCamera(nearPlaneOrigin: origin, columnDirection: camera.columnDirection,
                rowDirection: camera.rowDirection, viewDirection: camera.viewDirection,
                columnSpacing: camera.columnSpacing, rowSpacing: camera.rowSpacing,
                depth: support.extent.z * (1 + 2 * paddingFraction))
        }
    }

    private static func checked<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch let error as RenderingContractError { throw error }
        catch { throw RenderingContractError.cameraArithmeticOverflow }
    }
}
