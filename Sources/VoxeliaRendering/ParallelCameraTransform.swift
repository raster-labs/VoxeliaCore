// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaSpatial

extension ParallelRenderCamera {
    /// Constructs square raster spacing from a near-plane centre, far-plane
    /// centre and an orthogonal up direction. All distances share caller units.
    public init(
        nearPlaneCenter: FinitePoint3D, farPlaneCenter: FinitePoint3D,
        up: FiniteVector3D, verticalExtent: Double, viewport: RenderViewport
    ) throws {
        guard verticalExtent.isFinite, verticalExtent > 0 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        self = try Self.checkedTransform {
            let displacement = try nearPlaneCenter.displacement(to: farPlaneCenter)
            let view = try displacement.normalized()
            let upward = try up.normalized()
            let column = try view.vector.cross(upward.vector).normalized()
            let row = try upward.vector.scaled(by: -1).normalized()
            let spacing = verticalExtent / Double(viewport.rows)
            return try Self.centered(at: nearPlaneCenter, column: column, row: row, view: view,
                columnSpacing: spacing, rowSpacing: spacing, depth: displacement.magnitude(), viewport: viewport)
        }
    }

    public func nearPlaneCenter(in viewport: RenderViewport) throws -> FinitePoint3D {
        try Self.checkedTransform {
            try nearPlaneOrigin
                .adding(columnDirection.vector.scaled(by: Double(viewport.columns - 1) * 0.5 * columnSpacing))
                .adding(rowDirection.vector.scaled(by: Double(viewport.rows - 1) * 0.5 * rowSpacing))
        }
    }

    public func farPlaneCenter(in viewport: RenderViewport) throws -> FinitePoint3D {
        try Self.checkedTransform {
            try nearPlaneCenter(in: viewport).adding(viewDirection.vector.scaled(by: depth))
        }
    }

    /// Continuous raster displacements, independent of pointer recognition.
    public func translatedByRaster(columns: Double, rows: Double) throws -> Self {
        guard columns.isFinite, rows.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        if columns == 0, rows == 0 { return self }
        return try Self.checkedTransform {
            let origin = try nearPlaneOrigin.adding(columnDirection.vector.scaled(by: columns * columnSpacing))
                .adding(rowDirection.vector.scaled(by: rows * rowSpacing))
            return try Self(nearPlaneOrigin: origin, columnDirection: columnDirection, rowDirection: rowDirection,
                viewDirection: viewDirection, columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: depth)
        }
    }

    /// Changes scale about the near-plane centre while retaining pixel aspect,
    /// orientation and depth. The caller supplies every extent and bound.
    public func replacingVerticalExtent(_ extent: Double, in viewport: RenderViewport) throws -> Self {
        guard extent.isFinite, extent > 0 else { throw RenderingContractError.nonPositiveCameraExtent }
        let height = rowSpacing * Double(viewport.rows)
        guard height.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        if extent == height { return self }
        return try Self.checkedTransform {
            let scale = extent / height
            return try Self.centered(at: nearPlaneCenter(in: viewport), column: columnDirection,
                row: rowDirection, view: viewDirection, columnSpacing: columnSpacing * scale,
                rowSpacing: rowSpacing * scale, depth: depth, viewport: viewport)
        }
    }

    /// Yaw about the current up axis, then pitch about the yawed column axis.
    /// Both rotate about the midpoint of the central finite ray. Ordering is
    /// explicit; there are no gesture limits, preferred axes or angle clamps.
    public func orbited(
        azimuthRadians: Double, elevationRadians: Double, in viewport: RenderViewport
    ) throws -> Self {
        guard azimuthRadians.isFinite, elevationRadians.isFinite else {
            throw RenderingContractError.cameraArithmeticOverflow
        }
        if azimuthRadians == 0, elevationRadians == 0 { return self }
        return try Self.checkedTransform {
            let pivot = try nearPlaneCenter(in: viewport).adding(viewDirection.vector.scaled(by: depth * 0.5))
            let up = try rowDirection.vector.scaled(by: -1).normalized()
            let yawedView = try Self.rotated(viewDirection.vector, axis: up, angle: azimuthRadians).normalized()
            let pitchAxis = try yawedView.vector.cross(up.vector).normalized()
            let view = try Self.rotated(yawedView.vector, axis: pitchAxis, angle: elevationRadians).normalized()
            let pitchedUp = try Self.rotated(up.vector, axis: pitchAxis, angle: elevationRadians)
            let column = try view.vector.cross(pitchedUp).normalized()
            let row = try view.vector.cross(column.vector).normalized()
            let centre = try pivot.adding(view.vector.scaled(by: -depth * 0.5))
            return try Self.centered(at: centre, column: column, row: row, view: view,
                columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: depth, viewport: viewport)
        }
    }

    private static func centered(
        at centre: FinitePoint3D, column: UnitVector3D, row: UnitVector3D, view: UnitVector3D,
        columnSpacing: Double, rowSpacing: Double, depth: Double, viewport: RenderViewport
    ) throws -> Self {
        let origin = try centre
            .adding(column.vector.scaled(by: -Double(viewport.columns - 1) * 0.5 * columnSpacing))
            .adding(row.vector.scaled(by: -Double(viewport.rows - 1) * 0.5 * rowSpacing))
        return try Self(nearPlaneOrigin: origin, columnDirection: column, rowDirection: row,
            viewDirection: view, columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: depth)
    }

    private static func rotated(_ vector: FiniteVector3D, axis: UnitVector3D, angle: Double) throws -> FiniteVector3D {
        let sinePart = try axis.vector.cross(vector).scaled(by: sin(angle))
        let cosinePart = try vector.scaled(by: cos(angle))
        let axialPart = try axis.vector.scaled(by: axis.vector.dot(vector) * (1 - cos(angle)))
        return try FiniteVector3D(x: cosinePart.x + sinePart.x + axialPart.x,
            y: cosinePart.y + sinePart.y + axialPart.y, z: cosinePart.z + sinePart.z + axialPart.z)
    }

    private static func checkedTransform<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch let error as RenderingContractError { throw error }
        catch { throw RenderingContractError.cameraArithmeticOverflow }
    }
}
