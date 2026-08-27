// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaGeometry
import VoxeliaSpatial

public struct RenderViewport: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    public let pixelCount: Int

    public init(columns: Int, rows: Int) throws {
        guard columns > 0, rows > 0 else {
            throw RenderingContractError.invalidViewportDimensions(
                columns: columns, rows: rows
            )
        }
        let count: Int
        do {
            count = try VoxeliaCheckedArithmetic.product(
                [columns, rows], field: "renderViewportPixelCount"
            )
        } catch {
            throw RenderingContractError.viewportPixelCountOverflow
        }
        self.columns = columns
        self.rows = rows
        pixelCount = count
    }
}

public struct ParallelRenderCamera: Hashable, Sendable {
    public let nearPlaneOrigin: FinitePoint3D
    public let columnDirection: UnitVector3D
    public let rowDirection: UnitVector3D
    public let viewDirection: UnitVector3D
    public let columnSpacing: Double
    public let rowSpacing: Double
    public let depth: Double
    public let contentIdentity: VoxeliaDigest

    public init(
        nearPlaneOrigin: FinitePoint3D,
        columnDirection: UnitVector3D,
        rowDirection: UnitVector3D,
        viewDirection: UnitVector3D,
        columnSpacing: Double,
        rowSpacing: Double,
        depth: Double
    ) throws {
        guard columnSpacing.isFinite, rowSpacing.isFinite, depth.isFinite,
              columnSpacing > 0, rowSpacing > 0, depth > 0 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        do {
            _ = try CartesianFrame3D(
                origin: nearPlaneOrigin,
                xAxis: columnDirection,
                yAxis: rowDirection,
                zAxis: viewDirection
            )
        } catch {
            throw RenderingContractError.nonOrthonormalCameraFrame
        }
        self.nearPlaneOrigin = nearPlaneOrigin
        self.columnDirection = columnDirection
        self.rowDirection = rowDirection
        self.viewDirection = viewDirection
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.depth = depth
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.parallel-camera.v1")
        )
        try Self.append(nearPlaneOrigin, to: &encoder)
        try Self.append(columnDirection, to: &encoder)
        try Self.append(rowDirection, to: &encoder)
        try Self.append(viewDirection, to: &encoder)
        try encoder.append(columnSpacing)
        try encoder.append(rowSpacing)
        try encoder.append(depth)
        contentIdentity = encoder.finalize()
    }

    public func ray(
        column: Int,
        row: Int,
        viewport: RenderViewport
    ) throws -> FiniteRaySegment3D {
        guard (0..<viewport.columns).contains(column),
              (0..<viewport.rows).contains(row) else {
            throw RenderingContractError.rasterCoordinateOutOfBounds
        }
        do {
            let columnOffset = try columnDirection.vector.scaled(
                by: Double(column) * columnSpacing
            )
            let rowOffset = try rowDirection.vector.scaled(
                by: Double(row) * rowSpacing
            )
            return try FiniteRaySegment3D(
                start: nearPlaneOrigin.adding(columnOffset).adding(rowOffset),
                direction: viewDirection,
                length: depth
            )
        } catch let error as RenderingContractError {
            throw error
        } catch {
            throw RenderingContractError.cameraArithmeticOverflow
        }
    }

    private static func append(
        _ point: FinitePoint3D,
        to encoder: inout CanonicalDigestEncoder
    ) throws {
        try encoder.append(point.x)
        try encoder.append(point.y)
        try encoder.append(point.z)
    }

    private static func append(
        _ vector: UnitVector3D,
        to encoder: inout CanonicalDigestEncoder
    ) throws {
        try encoder.append(vector.x)
        try encoder.append(vector.y)
        try encoder.append(vector.z)
    }
}
