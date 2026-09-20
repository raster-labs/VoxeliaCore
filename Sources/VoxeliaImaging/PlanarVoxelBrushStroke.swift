// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public enum PlanarVoxelBrushError: String, Error, Sendable {
    case invalidParameters = "VOX-BRUSH-001"
    case workLimitExceeded = "VOX-BRUSH-002"
    case outputLimitExceeded = "VOX-BRUSH-003"
    case arithmeticOverflow = "VOX-BRUSH-004"
}

/// A closed union of planar capsules, extruded through an explicit closed depth
/// band. Coordinates and radius use the frame's world units. A single point is a
/// disk; repeated points are allowed. This contains no gesture or medical policy.
public struct PlanarVoxelBrushStroke: Hashable, Sendable {
    public let frame: CartesianFrame3D
    public let points: [FinitePoint2D]
    public let radius: Double
    public let halfDepth: Double

    public init(frame: CartesianFrame3D, points: [FinitePoint2D], radius: Double,
                halfDepth: Double, maximumPointCount: Int) throws {
        try Task.checkCancellation()
        guard maximumPointCount > 0, !points.isEmpty, points.count <= maximumPointCount,
              radius.isFinite, radius > 0, halfDepth.isFinite, halfDepth >= 0 else {
            throw PlanarVoxelBrushError.invalidParameters
        }
        self.frame = frame; self.points = points; self.radius = radius
        self.halfDepth = halfDepth == 0 ? 0 : halfDepth
    }

    /// Worst-case point/segment tests are preflighted before scanning or output
    /// allocation. Output is unique and x-fastest, then y, then z; input geometry
    /// and masks are untouched. The caller budgets the retained edit-array payload.
    /// Conservative subdivision adds at most 2*N-1 interval-box tests for N source
    /// voxels; maximumTests retains the full-grid point/segment-test ceiling.
    public func assignments(in geometry: VoxelCenterGeometry, included: Bool,
                            maximumTests: Int, maximumEdits: Int) throws -> [VoxelMembershipEdit] {
        try Task.checkCancellation()
        guard maximumTests >= 0, maximumEdits >= 0 else { throw PlanarVoxelBrushError.invalidParameters }
        let dimensions = geometry.dimensions
        let (planeCount, planeOverflow) = dimensions.x.multipliedReportingOverflow(by: dimensions.y)
        let (count, countOverflow) = planeCount.multipliedReportingOverflow(by: dimensions.z)
        let (tests, testOverflow) = count.multipliedReportingOverflow(by: max(1, points.count - 1))
        guard !planeOverflow, !countOverflow, !testOverflow, tests <= maximumTests else {
            throw PlanarVoxelBrushError.workLimitExceeded
        }
        var result: [VoxelMembershipEdit] = []
        try PlanarVoxelBrushCandidates(geometry: geometry, stroke: self).visit { column, row, slice in
            guard try contains(geometry.worldCenter(x: column, y: row, z: slice)) else { return }
            guard result.count < maximumEdits else { throw PlanarVoxelBrushError.outputLimitExceeded }
            result.append(.init(voxel: .init(x: column, y: row, z: slice), included: included))
        }
        try Task.checkCancellation()
        return result
    }

    public func contains(_ worldPoint: FinitePoint3D) throws -> Bool {
        try Task.checkCancellation()
        let delta = try frame.origin.displacement(to: worldPoint)
        let depth = try delta.dot(frame.zAxis.vector)
        guard abs(depth) <= halfDepth else { return false }
        let point = try FinitePoint2D(x: delta.dot(frame.xAxis.vector), y: delta.dot(frame.yAxis.vector))
        var previous = points[0]
        if points.count == 1 { return try near(point, previous, previous) }
        for index in 1..<points.count {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let current = points[index]
            if try near(point, previous, current) { return true }
            previous = current
        }
        return false
    }

    private func near(_ point: FinitePoint2D, _ start: FinitePoint2D, _ end: FinitePoint2D) throws -> Bool {
        let deltaX = try finite(end.x - start.x), deltaY = try finite(end.y - start.y)
        let pointX = try finite(point.x - start.x), pointY = try finite(point.y - start.y)
        let scale = max(abs(deltaX), abs(deltaY))
        var fraction = 0.0
        if scale > 0 {
            let unitX = deltaX / scale, unitY = deltaY / scale
            let along = try finite(try finite(pointX * unitX + pointY * unitY) / scale)
            fraction = min(1, max(0, along / (unitX * unitX + unitY * unitY)))
        }
        let residualX = try finite(pointX - fraction * deltaX), residualY = try finite(pointY - fraction * deltaY)
        let distanceScale = max(abs(residualX), abs(residualY))
        if distanceScale == 0 { return true }
        if distanceScale > radius { return false }
        let normalizedX = residualX / distanceScale, normalizedY = residualY / distanceScale
        return (normalizedX * normalizedX + normalizedY * normalizedY).squareRoot() <= radius / distanceScale
    }

    private func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw PlanarVoxelBrushError.arithmeticOverflow }
        return value
    }
}
