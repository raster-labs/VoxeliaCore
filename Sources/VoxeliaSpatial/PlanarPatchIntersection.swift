// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum PlanarPatchIntersectionError: Error, Equatable, Sendable {
    case invalidExtent
    case invalidLimits
    case arithmeticUnavailable
}

/// A bounded rectangle in an orthonormal frame, in caller-defined common units.
/// Its local bounds are [0, width] × [0, height]; no image or physical units are inferred.
public struct PlanarPatch3D: Hashable, Sendable {
    public let frame: CartesianFrame3D
    public let width: Double
    public let height: Double

    public init(frame: CartesianFrame3D, width: Double, height: Double) throws {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw PlanarPatchIntersectionError.invalidExtent
        }
        self.frame = frame
        self.width = width
        self.height = height
    }
}

/// The caller supplies angular stability and length/boundary tolerances.
/// Lengths use the same common units as the patch extents and frame origins.
public struct PlanarPatchIntersectionLimits: Hashable, Sendable {
    public let minimumSineAngle: Double
    public let minimumSegmentLength: Double
    public let boundaryTolerance: Double

    public init(minimumSineAngle: Double, minimumSegmentLength: Double, boundaryTolerance: Double) throws {
        guard minimumSineAngle.isFinite, minimumSineAngle > 0, minimumSineAngle <= 1,
              minimumSegmentLength.isFinite, minimumSegmentLength >= 0,
              boundaryTolerance.isFinite, boundaryTolerance >= 0 else {
            throw PlanarPatchIntersectionError.invalidLimits
        }
        self.minimumSineAngle = minimumSineAngle
        self.minimumSegmentLength = minimumSegmentLength
        self.boundaryTolerance = boundaryTolerance
    }
}

public struct PlanarPatchIntersectionSegment: Hashable, Sendable {
    public let sourceStart: FinitePoint2D
    public let sourceEnd: FinitePoint2D
    public let targetStart: FinitePoint2D
    public let targetEnd: FinitePoint2D
}

public enum PlanarPatchIntersectionOutcome: Hashable, Sendable {
    case segment(PlanarPatchIntersectionSegment)
    case parallel
    case disjoint
}

public enum PlanarPatchIntersection {
    /// Solve the source plane equation in target-local coordinates, then clip
    /// its parameter interval against both rectangles. No corner sampling or
    /// domain-specific defaults enter this operation. Point contacts are disjoint.
    public static func evaluate(source: PlanarPatch3D, target: PlanarPatch3D,
                                limits: PlanarPatchIntersectionLimits) throws -> PlanarPatchIntersectionOutcome {
        let offset = try source.frame.origin.displacement(to: target.frame.origin)
        let normal = source.frame.zAxis.vector
        let a = try normal.dot(target.frame.xAxis.vector)
        let b = try normal.dot(target.frame.yAxis.vector)
        let sine = (a * a + b * b).squareRoot()
        guard sine >= limits.minimumSineAngle else { return .parallel }
        let c = try normal.dot(offset)
        let distance = try finite(-c / sine)
        let base = try FinitePoint2D(x: distance * (a / sine), y: distance * (b / sine))
        var dx = -b / sine
        var dy = a / sine
        if dx < 0 || (dx == 0 && dy < 0) { dx = -dx; dy = -dy }
        let xx = try source.frame.xAxis.vector.dot(target.frame.xAxis.vector)
        let xy = try source.frame.xAxis.vector.dot(target.frame.yAxis.vector)
        let yx = try source.frame.yAxis.vector.dot(target.frame.xAxis.vector)
        let yy = try source.frame.yAxis.vector.dot(target.frame.yAxis.vector)
        let sourceBase = try FinitePoint2D(
            x: source.frame.xAxis.vector.dot(offset) + base.x * xx + base.y * xy,
            y: source.frame.yAxis.vector.dot(offset) + base.x * yx + base.y * yy)
        let sourceDX = try finite(dx * xx + dy * xy)
        let sourceDY = try finite(dx * yx + dy * yy)
        var interval = Interval()
        guard try interval.clip(base: base.x, direction: dx, extent: target.width),
              try interval.clip(base: base.y, direction: dy, extent: target.height),
              try interval.clip(base: sourceBase.x, direction: sourceDX, extent: source.width),
              try interval.clip(base: sourceBase.y, direction: sourceDY, extent: source.height) else { return .disjoint }
        let length = try finite(interval.upper - interval.lower)
        guard length > limits.minimumSegmentLength else { return .disjoint }
        func point(_ base: FinitePoint2D, _ dx: Double, _ dy: Double,
                   at parameter: Double, in patch: PlanarPatch3D) throws -> FinitePoint2D {
            try FinitePoint2D(
                x: bounded(base.x + parameter * dx, extent: patch.width, tolerance: limits.boundaryTolerance),
                y: bounded(base.y + parameter * dy, extent: patch.height, tolerance: limits.boundaryTolerance))
        }
        return try .segment(PlanarPatchIntersectionSegment(
            sourceStart: point(sourceBase, sourceDX, sourceDY, at: interval.lower, in: source),
            sourceEnd: point(sourceBase, sourceDX, sourceDY, at: interval.upper, in: source),
            targetStart: point(base, dx, dy, at: interval.lower, in: target),
            targetEnd: point(base, dx, dy, at: interval.upper, in: target)))
    }

    private struct Interval {
        var lower = -Double.infinity
        var upper = Double.infinity

        mutating func clip(base: Double, direction: Double, extent: Double) throws -> Bool {
            if direction == 0 { return base >= 0 && base <= extent }
            let first = try finite(-base / direction)
            let second = try finite((extent - base) / direction)
            lower = max(lower, min(first, second))
            upper = min(upper, max(first, second))
            return lower <= upper
        }
    }

    private static func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw PlanarPatchIntersectionError.arithmeticUnavailable }
        return value
    }

    /// Clamp reconstruction roundoff only within the caller's explicit bound.
    private static func bounded(_ value: Double, extent: Double, tolerance: Double) throws -> Double {
        _ = try finite(value)
        if value < 0 {
            guard -value <= tolerance else { throw PlanarPatchIntersectionError.arithmeticUnavailable }
            return 0
        }
        if value > extent {
            guard value - extent <= tolerance else { throw PlanarPatchIntersectionError.arithmeticUnavailable }
            return extent
        }
        return value
    }
}
