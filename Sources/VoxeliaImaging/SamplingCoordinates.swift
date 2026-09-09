// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

/// Continuous pixel-centre coordinates and signed depth in the frame's world
/// units. A projection is geometric; it does not identify a sampled value.
public struct ScalarPlanePosition: Hashable, Sendable {
    public let pixel: FinitePoint2D
    public let depthOffset: Double

    fileprivate init(local: FiniteVector3D, grid: ScalarSamplingGrid) throws {
        pixel = try FinitePoint2D(x: local.x / grid.columnSpacing, y: local.y / grid.rowSpacing)
        depthOffset = local.z
    }
}

/// Bidirectional continuous geometry for a sampling plane, including reflected
/// frames. Integer coordinates name pixel centres, not their top-left corners.
public struct ScalarPlaneProjection: Sendable {
    public let grid: ScalarSamplingGrid
    private let coordinates: SamplingFrameCoordinates

    public init(grid: ScalarSamplingGrid) throws {
        self.grid = grid
        coordinates = try SamplingFrameCoordinates(frame: grid.frame)
    }

    public func worldPosition(at pixel: FinitePoint2D, depthOffset: Double = 0) throws -> FinitePoint3D {
        try grid.frame.origin
            .adding(grid.frame.xAxis.vector.scaled(by: pixel.x * grid.columnSpacing))
            .adding(grid.frame.yAxis.vector.scaled(by: pixel.y * grid.rowSpacing))
            .adding(grid.frame.zAxis.vector.scaled(by: depthOffset))
    }

    public func planePosition(of world: FinitePoint3D) throws -> ScalarPlanePosition {
        try ScalarPlanePosition(local: coordinates.localPosition(of: world), grid: grid)
    }

    /// Half-open pixel support. This does not test the source's voxel support.
    public func contains(_ pixel: FinitePoint2D) -> Bool {
        pixel.x >= -0.5 && pixel.x < Double(grid.columns) - 0.5
            && pixel.y >= -0.5 && pixel.y < Double(grid.rows) - 0.5
    }
}

/// Continuous original-grid coordinates without reading or retaining samples.
public struct VoxelCoordinateProjection: Sendable {
    public let geometry: VoxelCenterGeometry
    private let coordinates: SamplingFrameCoordinates

    public init(geometry: VoxelCenterGeometry) throws {
        self.geometry = geometry
        coordinates = try SamplingFrameCoordinates(frame: geometry.frame)
    }

    public func indexPosition(of world: FinitePoint3D) throws -> FinitePoint3D {
        let local = try coordinates.localPosition(of: world)
        return try FinitePoint3D(x: local.x / geometry.spacing.x,
            y: local.y / geometry.spacing.y, z: local.z / geometry.spacing.z)
    }

    /// Physical voxel support uses [-0.5, count-0.5) on each index axis.
    public func contains(_ world: FinitePoint3D) throws -> Bool {
        let index = try indexPosition(of: world)
        return index.x >= -0.5 && index.x < Double(geometry.dimensions.x) - 0.5
            && index.y >= -0.5 && index.y < Double(geometry.dimensions.y) - 0.5
            && index.z >= -0.5 && index.z < Double(geometry.dimensions.z) - 0.5
    }
}

extension ScalarVolumePlaneStack {
    /// Selects the nearest depth plane, breaking exact halfway ties toward the
    /// increasing index. Endpoint clamping is explicit and does not establish
    /// whether a point is inside the source volume or the in-plane field of view.
    public func nearestPlaneIndex(to world: FinitePoint3D, clampingToEndpoints: Bool) throws -> Int {
        let offset = try ScalarPlaneProjection(grid: firstGrid).planePosition(of: world).depthOffset
        if planeCount == 1 {
            guard clampingToEndpoints || offset == 0 else { throw ImagingContractError.invalidSamplingDepth }
            return 0
        }
        let index = offset / planeSpacing
        guard index.isFinite else { throw ImagingContractError.nonFiniteSamplingCoordinate }
        guard clampingToEndpoints || (index >= 0 && index <= Double(planeCount - 1)) else {
            throw ImagingContractError.invalidSamplingDepth
        }
        let bounded = min(Double(planeCount - 1), max(0, index))
        guard let result = Int(exactly: bounded.rounded(.toNearestOrAwayFromZero)) else {
            throw ImagingContractError.samplingWorkOverflow
        }
        return result
    }
}

/// Invert only the unit-axis basis, then divide spacing separately. Subtract
/// the origin before applying it to retain local precision at large offsets.
private struct SamplingFrameCoordinates: Sendable {
    let frame: CartesianFrame3D
    let inverseBasis: AffineTransform3D

    init(frame: CartesianFrame3D) throws {
        self.frame = frame
        inverseBasis = try AffineTransform3D(rowMajor: [
            frame.xAxis.x, frame.yAxis.x, frame.zAxis.x, 0,
            frame.xAxis.y, frame.yAxis.y, frame.zAxis.y, 0,
            frame.xAxis.z, frame.yAxis.z, frame.zAxis.z, 0,
            0, 0, 0, 1,
        ]).inverted()
    }

    func localPosition(of world: FinitePoint3D) throws -> FiniteVector3D {
        try inverseBasis.transform(frame.origin.displacement(to: world))
    }
}
