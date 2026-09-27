// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import VoxeliaSpatial

extension PlanarBinaryMask {
    /// Query actual occupied pixel cells in the supplied viewport coordinates.
    /// Run rectangles include their boundaries for inclusive selection; point
    /// sampling retains its separate half-open membership convention. No mask
    /// bounding box or contour approximation substitutes for occupied cells.
    public func intersects(_ query: PlanarRectangleQuery, viewport: ScalarPlaneContinuousViewport,
                           maximumPixelCount: Int, maximumRunCount: Int) throws -> Bool {
        try Task.checkCancellation()
        guard viewport.base.referenceGrid.columns == columns, viewport.base.referenceGrid.rows == rows else {
            throw PlanarVoxelBrushError.invalidParameters
        }
        let occupied = try runs(maximumRunCount: maximumRunCount, maximumPixelCount: maximumPixelCount)
        for run in occupied {
            try Task.checkCancellation()
            let left = Double(run.firstColumn) - 0.5
            let right = Double(run.firstColumn + run.columnCount) - 0.5
            let top = Double(run.row) - 0.5, bottom = Double(run.row) + 0.5
            let corners = try [FinitePoint2D(x: left, y: top), FinitePoint2D(x: right, y: top),
                FinitePoint2D(x: right, y: bottom), FinitePoint2D(x: left, y: bottom)]
            let projected = try corners.map { try viewport.viewportPosition(for: $0) }
            if try query.intersects(projected, closed: true, maximumPointCount: 4) { return true }
        }
        return false
    }
}
