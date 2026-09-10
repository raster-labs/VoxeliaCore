// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

extension ParallelRenderCamera {
    /// Reframes a changed viewport about the same central finite ray, preserving
    /// vertical pixel-support extent and the ratio of column to row spacing.
    /// Horizontal field of view changes with the viewport's aspect ratio.
    /// This preserves pixel aspect when the viewing area changes shape; use
    /// `resampled` when changing only ray density within a fixed physical view.
    public func resizedPreservingVerticalExtent(
        from source: RenderViewport, to destination: RenderViewport
    ) throws -> Self {
        if source == destination { return self }
        let height = rowSpacing * Double(source.rows)
        guard height.isFinite else { throw RenderingContractError.cameraArithmeticOverflow }
        let scale = Double(source.rows) / Double(destination.rows)
        let columns = columnSpacing * scale
        let rows = rowSpacing * scale
        guard columns.isFinite, rows.isFinite, columns > 0, rows > 0 else {
            throw RenderingContractError.cameraArithmeticOverflow
        }
        do {
            let origin = try nearPlaneCenter(in: source)
                .adding(columnDirection.vector.scaled(by: -Double(destination.columns - 1) * 0.5 * columns))
                .adding(rowDirection.vector.scaled(by: -Double(destination.rows - 1) * 0.5 * rows))
            return try Self(nearPlaneOrigin: origin, columnDirection: columnDirection,
                rowDirection: rowDirection, viewDirection: viewDirection,
                columnSpacing: columns, rowSpacing: rows, depth: depth)
        } catch let error as RenderingContractError { throw error }
        catch { throw RenderingContractError.cameraArithmeticOverflow }
    }
}
