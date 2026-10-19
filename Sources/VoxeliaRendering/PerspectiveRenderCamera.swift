// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaCore
import VoxeliaGeometry
import VoxeliaSpatial

/// Configurable Blinn-Phong lighting parameters for 3D volume and iso-surface rendering.
public struct BlinnPhongLightingConfiguration: Hashable, Sendable {
    public let ambient: Double
    public let diffuse: Double
    public let specular: Double
    public let shininess: Double
    public let name: String

    public init(
        name: String = "Default",
        ambient: Double,
        diffuse: Double,
        specular: Double,
        shininess: Double
    ) throws {
        guard ambient.isFinite, diffuse.isFinite, specular.isFinite, shininess.isFinite,
              (0...1).contains(ambient), (0...1).contains(diffuse), (0...1).contains(specular),
              shininess >= 1.0, shininess <= 256.0 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        self.name = name
        self.ambient = ambient
        self.diffuse = diffuse
        self.specular = specular
        self.shininess = shininess
    }

    private init(
        uncheckedName name: String,
        ambient: Double,
        diffuse: Double,
        specular: Double,
        shininess: Double
    ) {
        self.name = name
        self.ambient = ambient
        self.diffuse = diffuse
        self.specular = specular
        self.shininess = shininess
    }

    public static let standard = BlinnPhongLightingConfiguration(
        uncheckedName: "Default", ambient: 0.15, diffuse: 0.70, specular: 0.30, shininess: 25.0
    )

    public static let glossy = BlinnPhongLightingConfiguration(
        uncheckedName: "Glossy", ambient: 0.12, diffuse: 0.65, specular: 0.55, shininess: 48.0
    )

    public static let matte = BlinnPhongLightingConfiguration(
        uncheckedName: "Matte", ambient: 0.25, diffuse: 0.75, specular: 0.05, shininess: 8.0
    )

    public static let bone = BlinnPhongLightingConfiguration(
        uncheckedName: "Bone", ambient: 0.18, diffuse: 0.72, specular: 0.22, shininess: 24.0
    )

    public static let endoscopy = BlinnPhongLightingConfiguration(
        uncheckedName: "Endoscopy", ambient: 0.20, diffuse: 0.72, specular: 0.35, shininess: 32.0
    )
}

/// Ordered perspective rays across a 2D viewport.
public struct PerspectiveRayBundle: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    public let rays: [FiniteRaySegment3D]

    public init(columns: Int, rows: Int, rays: [FiniteRaySegment3D]) throws {
        let viewport = try RenderViewport(columns: columns, rows: rows)
        guard rays.count == viewport.pixelCount else {
            throw RenderingContractError.rasterCoordinateOutOfBounds
        }
        self.columns = columns
        self.rows = rows
        self.rays = rays
    }
}

/// Perspective frustum camera for 3D virtual endoscopy, fly-through navigation,
/// and perspective 3D volume/surface rendering.
public struct PerspectiveRenderCamera: Hashable, Sendable {
    public let origin: FinitePoint3D
    public let columnDirection: UnitVector3D
    public let rowDirection: UnitVector3D
    public let viewDirection: UnitVector3D
    public let verticalFieldOfViewRadians: Double
    public let nearClipDistance: Double
    public let farClipDistance: Double
    public let contentIdentity: VoxeliaDigest

    public init(
        origin: FinitePoint3D,
        columnDirection: UnitVector3D,
        rowDirection: UnitVector3D,
        viewDirection: UnitVector3D,
        verticalFieldOfViewRadians: Double,
        nearClipDistance: Double,
        farClipDistance: Double
    ) throws {
        guard verticalFieldOfViewRadians.isFinite,
              verticalFieldOfViewRadians > 0.01,
              verticalFieldOfViewRadians < (.pi - 0.01),
              nearClipDistance.isFinite, farClipDistance.isFinite,
              nearClipDistance >= 0.0,
              farClipDistance > nearClipDistance else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        do {
            _ = try CartesianFrame3D(
                origin: origin,
                xAxis: columnDirection,
                yAxis: rowDirection,
                zAxis: viewDirection
            )
        } catch {
            throw RenderingContractError.nonOrthonormalCameraFrame
        }
        self.origin = origin
        self.columnDirection = columnDirection
        self.rowDirection = rowDirection
        self.viewDirection = viewDirection
        self.verticalFieldOfViewRadians = verticalFieldOfViewRadians
        self.nearClipDistance = nearClipDistance
        self.farClipDistance = farClipDistance

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.perspective-camera.v1")
        )
        for scalar in [
            origin.x, origin.y, origin.z,
            columnDirection.x, columnDirection.y, columnDirection.z,
            rowDirection.x, rowDirection.y, rowDirection.z,
            viewDirection.x, viewDirection.y, viewDirection.z,
            verticalFieldOfViewRadians, nearClipDistance, farClipDistance,
        ] {
            try encoder.append(scalar)
        }
        contentIdentity = encoder.finalize()
    }

    /// Generates the world-space perspective ray for pixel `(column, row)` in `viewport`.
    public func ray(
        column: Int,
        row: Int,
        viewport: RenderViewport
    ) throws -> FiniteRaySegment3D {
        guard (0..<viewport.columns).contains(column),
              (0..<viewport.rows).contains(row) else {
            throw RenderingContractError.rasterCoordinateOutOfBounds
        }
        let aspect = Double(viewport.columns) / Double(viewport.rows)
        let halfHeight = tan(verticalFieldOfViewRadians * 0.5)
        let halfWidth = halfHeight * aspect
        let normalizedX = viewport.columns > 1
            ? (2.0 * (Double(column) + 0.5) / Double(viewport.columns) - 1.0)
            : 0.0
        let normalizedY = viewport.rows > 1
            ? (2.0 * (Double(row) + 0.5) / Double(viewport.rows) - 1.0)
            : 0.0
        do {
            let colOffset = try columnDirection.vector.scaled(by: normalizedX * halfWidth)
            let rowOffset = try rowDirection.vector.scaled(by: normalizedY * halfHeight)
            let unnormalized = try FiniteVector3D(
                x: viewDirection.x + colOffset.x + rowOffset.x,
                y: viewDirection.y + colOffset.y + rowOffset.y,
                z: viewDirection.z + colOffset.z + rowOffset.z
            )
            let direction = try unnormalized.normalized()
            let rayStart = nearClipDistance > 0
                ? try origin.adding(direction.vector.scaled(by: nearClipDistance))
                : origin
            return try FiniteRaySegment3D(
                start: rayStart,
                direction: direction,
                length: farClipDistance - nearClipDistance
            )
        } catch {
            throw RenderingContractError.cameraArithmeticOverflow
        }
    }

    /// Generates the complete ordered perspective ray bundle for `viewport`.
    public func rayBundle(viewport: RenderViewport) throws -> PerspectiveRayBundle {
        var rays = [FiniteRaySegment3D]()
        rays.reserveCapacity(viewport.pixelCount)
        for row in 0..<viewport.rows {
            for column in 0..<viewport.columns {
                rays.append(try ray(column: column, row: row, viewport: viewport))
            }
        }
        return try PerspectiveRayBundle(
            columns: viewport.columns,
            rows: viewport.rows,
            rays: rays
        )
    }

    /// Converts the perspective camera at a given focal depth into an equivalent
    /// `ParallelRenderCamera` so orthographic GPU pipelines can approximate focal plane views.
    public func equivalentParallelCamera(
        focalDistance: Double,
        viewport: RenderViewport
    ) throws -> ParallelRenderCamera {
        guard focalDistance.isFinite, focalDistance > 0 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        let halfHeight = tan(verticalFieldOfViewRadians * 0.5) * focalDistance
        let halfWidth = halfHeight * (Double(viewport.columns) / Double(viewport.rows))
        let rowSpacing = (2.0 * halfHeight) / Double(max(viewport.rows, 1))
        let columnSpacing = (2.0 * halfWidth) / Double(max(viewport.columns, 1))
        let nearOrigin = try origin
            .adding(viewDirection.vector.scaled(by: nearClipDistance))
            .adding(columnDirection.vector.scaled(by: -halfWidth + columnSpacing * 0.5))
            .adding(rowDirection.vector.scaled(by: -halfHeight + rowSpacing * 0.5))
        return try ParallelRenderCamera(
            nearPlaneOrigin: nearOrigin,
            columnDirection: columnDirection,
            rowDirection: rowDirection,
            viewDirection: viewDirection,
            columnSpacing: columnSpacing,
            rowSpacing: rowSpacing,
            depth: farClipDistance - nearClipDistance
        )
    }

    /// Translates the camera along its viewing direction (`forwardDelta`), right (`rightDelta`), and up (`upDelta`).
    public func translated(
        forward forwardDelta: Double = 0,
        right rightDelta: Double = 0,
        up upDelta: Double = 0
    ) throws -> PerspectiveRenderCamera {
        let nextOrigin = try origin
            .adding(viewDirection.vector.scaled(by: forwardDelta))
            .adding(columnDirection.vector.scaled(by: rightDelta))
            .adding(rowDirection.vector.scaled(by: upDelta))
        return try PerspectiveRenderCamera(
            origin: nextOrigin,
            columnDirection: columnDirection,
            rowDirection: rowDirection,
            viewDirection: viewDirection,
            verticalFieldOfViewRadians: verticalFieldOfViewRadians,
            nearClipDistance: nearClipDistance,
            farClipDistance: farClipDistance
        )
    }

    /// Rotates the camera orientation around its local yaw (rowAxis), pitch (columnAxis), and roll (viewAxis).
    public func rotated(
        yawRadians: Double = 0,
        pitchRadians: Double = 0,
        rollRadians: Double = 0
    ) throws -> PerspectiveRenderCamera {
        do {
            var frame = try CartesianFrame3D(
                origin: origin,
                xAxis: columnDirection,
                yAxis: rowDirection,
                zAxis: viewDirection
            )
            if yawRadians != 0 {
                frame = try frame.rotatingAxes(around: frame.yAxis, angleRadians: yawRadians)
            }
            if pitchRadians != 0 {
                frame = try frame.rotatingAxes(around: frame.xAxis, angleRadians: pitchRadians)
            }
            if rollRadians != 0 {
                frame = try frame.rotatingAxes(around: frame.zAxis, angleRadians: rollRadians)
            }
            return try PerspectiveRenderCamera(
                origin: origin,
                columnDirection: frame.xAxis,
                rowDirection: frame.yAxis,
                viewDirection: frame.zAxis,
                verticalFieldOfViewRadians: verticalFieldOfViewRadians,
                nearClipDistance: nearClipDistance,
                farClipDistance: farClipDistance
            )
        } catch let error as RenderingContractError {
            throw error
        } catch {
            throw RenderingContractError.cameraArithmeticOverflow
        }
    }
}
