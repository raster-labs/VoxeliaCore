// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum PlanarRectangleQueryError: String, Error, Sendable {
    case invalidParameters = "VOX-PRQ-001"
    case pointLimitExceeded = "VOX-PRQ-002"
    case arithmeticUnavailable = "VOX-PRQ-003"
}

/// Inclusive axis-aligned query in caller-defined common units. Reversed and
/// degenerate bounds are supported. No tolerance, source identity or UI policy
/// is inferred. Closed paths use even-odd fill, including self-intersections.
public struct PlanarRectangleQuery: Hashable, Sendable {
    public let minimum: FinitePoint2D
    public let maximum: FinitePoint2D

    public init(first: FinitePoint2D, second: FinitePoint2D) throws {
        minimum = try .init(x: min(first.x, second.x), y: min(first.y, second.y))
        maximum = try .init(x: max(first.x, second.x), y: max(first.y, second.y))
    }

    /// True for a contained vertex, touching/crossing edge, or query wholly
    /// inside closed fill. Empty open paths return false; single points are
    /// admitted. Closed paths require three points. Work is linear and bounded
    /// before examination, including an early hit. No output arrays are created.
    public func intersects(_ points: [FinitePoint2D], closed: Bool, maximumPointCount: Int) throws -> Bool {
        try Task.checkCancellation()
        guard maximumPointCount > 0, !closed || points.count >= 3 else {
            throw PlanarRectangleQueryError.invalidParameters
        }
        guard points.count <= maximumPointCount else { throw PlanarRectangleQueryError.pointLimitExceeded }
        guard let first = points.first else { return false }
        var previous = first
        var inside = false
        for (index, point) in points.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            if contains(point) { return true }
            if index > 0 {
                if try intersectsSegment(previous, point) { return true }
                if closed, try crossesRay(previous, point) { inside.toggle() }
            }
            previous = point
        }
        if closed {
            if try intersectsSegment(previous, first) { return true }
            if try crossesRay(previous, first) { inside.toggle() }
        }
        return closed && inside
    }

    private func contains(_ point: FinitePoint2D) -> Bool {
        point.x >= minimum.x && point.x <= maximum.x && point.y >= minimum.y && point.y <= maximum.y
    }

    private func intersectsSegment(_ first: FinitePoint2D, _ second: FinitePoint2D) throws -> Bool {
        var lower = 0.0, upper = 1.0
        return try clip(first.x, second.x, minimum.x, maximum.x, lower: &lower, upper: &upper)
            && clip(first.y, second.y, minimum.y, maximum.y, lower: &lower, upper: &upper)
    }

    private func clip(_ first: Double, _ second: Double, _ minimum: Double, _ maximum: Double,
                      lower: inout Double, upper: inout Double) throws -> Bool {
        let delta = try finite(second - first)
        if delta == 0 { return first >= minimum && first <= maximum }
        let a = try finite(finite(minimum - first) / delta)
        let b = try finite(finite(maximum - first) / delta)
        lower = max(lower, min(a, b))
        upper = min(upper, max(a, b))
        return lower <= upper
    }

    /// Test one query corner; without any boundary intersection, the connected
    /// rectangle lies wholly inside or outside the path's even-odd filled set.
    private func crossesRay(_ first: FinitePoint2D, _ second: FinitePoint2D) throws -> Bool {
        guard (first.y > minimum.y) != (second.y > minimum.y) else { return false }
        let fraction = try finite(finite(minimum.y - first.y) / finite(second.y - first.y))
        let crossing = try finite(first.x + finite(fraction * finite(second.x - first.x)))
        return minimum.x < crossing
    }

    private func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw PlanarRectangleQueryError.arithmeticUnavailable }
        return value
    }
}
