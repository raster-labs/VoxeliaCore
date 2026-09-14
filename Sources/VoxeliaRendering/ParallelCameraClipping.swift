// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

extension ParallelRenderCamera {
    /// A continuous raster position at an explicit depth in the camera frame.
    /// Integer coordinates are ray centres; -0.5 is the outer pixel support.
    /// The caller owns viewport bounds and input interpretation.
    public func worldPoint(at raster: FinitePoint2D, depthOffset: Double) throws -> FinitePoint3D {
        guard depthOffset.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        return try nearPlaneOrigin
            .adding(columnDirection.vector.scaled(by: raster.x * columnSpacing))
            .adding(rowDirection.vector.scaled(by: raster.y * rowSpacing))
            .adding(viewDirection.vector.scaled(by: depthOffset))
    }

    /// Extrudes the directed raster line along the viewing direction. Positive
    /// means the left side in numerical raster coordinates: a line along +X
    /// retains +Y. This rule is independent of camera frame handedness. The
    /// returned world-space plane is immutable when the camera subsequently moves.
    public func halfSpace(through start: FinitePoint2D, and end: FinitePoint2D,
                          keepsPositive: Bool, boundaryTolerance: Double) throws -> HalfSpace3D {
        let dx = (end.x - start.x) * columnSpacing
        let dy = (end.y - start.y) * rowSpacing
        let normal = try FiniteVector3D(
            x: -dy * columnDirection.x + dx * rowDirection.x,
            y: -dy * columnDirection.y + dx * rowDirection.y,
            z: -dy * columnDirection.z + dx * rowDirection.z).normalized()
        return try HalfSpace3D(point: worldPoint(at: start, depthOffset: 0), normal: normal,
                              keepsPositive: keepsPositive, boundaryTolerance: boundaryTolerance)
    }

    /// Captures an immutable world-space extrusion of a simple raster polygon.
    /// Tolerance uses world units. The caller supplies already recognized input;
    /// no smoothing, simplification, vertex cap or anatomical default is inferred.
    public func polygonalPrism(rasterVertices: [FinitePoint2D], maximumVertexCount: Int,
                              removesInside: Bool, boundaryTolerance: Double) throws -> PolygonalPrism3D {
        let polygon = try SimplePolygon2D(vertices: rasterVertices.map {
            try FinitePoint2D(x: $0.x * columnSpacing, y: $0.y * rowSpacing)
        }, maximumVertexCount: maximumVertexCount, boundaryTolerance: boundaryTolerance)
        let frame = try CartesianFrame3D(origin: nearPlaneOrigin, xAxis: columnDirection,
                                        yAxis: rowDirection, zAxis: viewDirection)
        return PolygonalPrism3D(frame: frame, polygon: polygon, removesInside: removesInside)
    }
}
