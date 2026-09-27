// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// An additive rotation of an existing viewport about its output pixel centre,
/// followed by an explicit output-pixel translation. Positive radians rotate
/// clockwise in a raster whose rows increase downwards. No fit, snapping or
/// angle normalization is inferred. Callers that want translation after all
/// rotations supply an untranslated base and use this translation instead.
///
/// Non-square display aspect can make the inverse world map nonorthogonal.
/// Such maps use the existing row raster, never a falsely orthogonal plane.
public struct ScalarPlaneContinuousViewport: Hashable, Sendable {
    public let base: ScalarPlaneViewport
    public let angleRadians: Double
    public let translation: FinitePoint2D
    public let contentIdentity: VoxeliaDigest
    private let centre: FinitePoint2D
    private let axis: UnitVector3D

    public init(base: ScalarPlaneViewport, angleRadians: Double,
                translation: FinitePoint2D = .zero) throws {
        guard angleRadians.isFinite else { throw ImagingContractError.invalidSamplingGrid }
        self.base = base
        self.angleRadians = angleRadians == 0 ? 0 : angleRadians
        self.translation = translation
        centre = try .init(x: (Double(base.grid.columns) - 1) / 2,
            y: (Double(base.grid.rows) - 1) / 2)
        axis = try .init(x: 0, y: 0, z: 1)
        if angleRadians == 0, translation == .zero {
            contentIdentity = base.contentIdentity
        } else {
            var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.continuous-viewport.v1"))
            encoder.append(base.contentIdentity)
            try encoder.append(self.angleRadians)
            try encoder.append(translation.x)
            try encoder.append(translation.y)
            contentIdentity = encoder.finalize()
        }
        for column in [0, base.grid.columns - 1] {
            for row in [0, base.grid.rows - 1] {
                _ = try referencePosition(at: .init(x: Double(column), y: Double(row)))
            }
        }
    }

    public func viewportPosition(for reference: FinitePoint2D) throws -> FinitePoint2D {
        let position = try base.viewportPosition(for: reference)
        if angleRadians == 0 {
            return try .init(x: position.x + translation.x, y: position.y + translation.y)
        }
        let rotated = try FiniteVector3D(x: position.x - centre.x, y: position.y - centre.y, z: 0)
            .rotated(around: axis, angleRadians: angleRadians)
        return try .init(x: centre.x + rotated.x + translation.x, y: centre.y + rotated.y + translation.y)
    }

    public func referencePosition(at viewport: FinitePoint2D) throws -> FinitePoint2D {
        try base.referencePosition(at: basePosition(at: viewport))
    }

    /// Budget admission precedes row allocation; cancellation is checked during
    /// construction. Depth keeps the base grid's explicit direction.
    public func samplingGeometry(maximumRowCount: Int) throws -> ScalarSamplingGeometry {
        try Task.checkCancellation()
        guard maximumRowCount > 0 else { throw ScalarSamplingGeometryRefusal.invalidRowLimit }
        guard base.grid.rows <= maximumRowCount else { throw ScalarSamplingGeometryRefusal.rowLimitExceeded }
        if angleRadians == 0, translation == .zero { return .plane(base.grid) }
        let direction = try FiniteVector3D(x: 1, y: 0, z: 0).rotated(around: axis, angleRadians: -angleRadians)
        let first = try base.grid.frame.xAxis.vector.scaled(by: direction.x * base.grid.columnSpacing)
        let second = try base.grid.frame.yAxis.vector.scaled(by: direction.y * base.grid.rowSpacing)
        let step = try FiniteVector3D(x: first.x + second.x, y: first.y + second.y, z: first.z + second.z)
        let xAxis = try step.normalized()
        let zAxis = base.grid.frame.zAxis
        let yAxis = try zAxis.vector.cross(xAxis.vector).normalized()
        let projection = try ScalarPlaneProjection(grid: base.grid)
        var frames: [CartesianFrame3D] = []
        frames.reserveCapacity(base.grid.rows)
        for row in 0..<base.grid.rows {
            if row & 127 == 0 { try Task.checkCancellation() }
            let point = try basePosition(at: .init(x: 0, y: Double(row)))
            frames.append(try .init(origin: projection.worldPosition(at: point),
                xAxis: xAxis, yAxis: yAxis, zAxis: zAxis))
        }
        return try .rows(.init(frames: frames, columns: base.grid.columns,
            columnSpacing: step.magnitude(), maximumRowCount: maximumRowCount))
    }

    private func basePosition(at point: FinitePoint2D) throws -> FinitePoint2D {
        if angleRadians == 0 {
            return try .init(x: point.x - translation.x, y: point.y - translation.y)
        }
        let rotated = try FiniteVector3D(x: point.x - centre.x - translation.x,
            y: point.y - centre.y - translation.y, z: 0).rotated(around: axis, angleRadians: -angleRadians)
        return try .init(x: centre.x + rotated.x, y: centre.y + rotated.y)
    }
}
