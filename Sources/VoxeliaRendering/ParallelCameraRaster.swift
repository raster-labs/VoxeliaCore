// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

/// The geometric extent held fixed when changing a parallel camera's raster.
/// Selection belongs to the caller; neither policy changes the finite ray depth.
public enum ParallelCameraRasterPreservation: Hashable, Sendable {
    /// Preserve the rectangle extending half a pixel beyond the outer ray centres.
    /// Each axis is resampled independently, including singleton dimensions.
    case pixelSupport
    /// Preserve the first and last ray centres on both axes. A singleton axis
    /// must remain singleton because positive spacing cannot represent zero span.
    case rayEndpoints
}

public enum ParallelCameraRasterError: Error, Equatable, Sendable {
    case incompatibleSingletonAxis
}

extension ParallelRenderCamera {
    /// Changes raster density using an explicit geometric preservation rule.
    /// Supply the viewport to which this camera is currently bound. Orientation,
    /// handedness and depth remain unchanged; pixel aspect may change to retain
    /// both physical extents when integer raster aspect ratios differ.
    public func resampled(
        from source: RenderViewport, to destination: RenderViewport,
        preserving policy: ParallelCameraRasterPreservation
    ) throws -> Self {
        if source == destination { return self }
        do {
            let columns = try Self.resampledSpacing(columnSpacing, from: source.columns,
                to: destination.columns, preserving: policy)
            let rows = try Self.resampledSpacing(rowSpacing, from: source.rows,
                to: destination.rows, preserving: policy)
            let origin: FinitePoint3D
            switch policy {
            case .pixelSupport:
                origin = try nearPlaneOrigin
                    .adding(columnDirection.vector.scaled(by: (columns - columnSpacing) * 0.5))
                    .adding(rowDirection.vector.scaled(by: (rows - rowSpacing) * 0.5))
            case .rayEndpoints:
                origin = nearPlaneOrigin
            }
            return try Self(nearPlaneOrigin: origin, columnDirection: columnDirection,
                rowDirection: rowDirection, viewDirection: viewDirection,
                columnSpacing: columns, rowSpacing: rows, depth: depth)
        } catch let error as ParallelCameraRasterError { throw error }
        catch let error as RenderingContractError { throw error }
        catch { throw RenderingContractError.cameraArithmeticOverflow }
    }

    private static func resampledSpacing(
        _ spacing: Double, from sourceCount: Int, to destinationCount: Int,
        preserving policy: ParallelCameraRasterPreservation
    ) throws -> Double {
        if sourceCount == destinationCount { return spacing }
        let sourceIntervals: Int
        let destinationIntervals: Int
        switch policy {
        case .pixelSupport:
            sourceIntervals = sourceCount
            destinationIntervals = destinationCount
        case .rayEndpoints:
            guard sourceCount > 1, destinationCount > 1 else {
                throw ParallelCameraRasterError.incompatibleSingletonAxis
            }
            sourceIntervals = sourceCount - 1
            destinationIntervals = destinationCount - 1
        }
        let extent = spacing * Double(sourceIntervals)
        let result = extent / Double(destinationIntervals)
        guard extent.isFinite, result.isFinite, result > 0 else {
            throw RenderingContractError.cameraArithmeticOverflow
        }
        return result
    }
}
