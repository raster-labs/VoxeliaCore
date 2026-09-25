// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif


public enum PlanarPathDeformationError: String, Error, Sendable {
    case invalidParameters = "VOX-PDEF-001"
    case pointLimitExceeded = "VOX-PDEF-002"
    case nonFiniteGeometry = "VOX-PDEF-003"
}

/// Compact-support displacement of an open or closed planar path. Original
/// vertices are retained; only edges intersecting the influence disk gain points.
/// Radius, displacement and subdivision spacing share the caller's coordinate units.
/// This operation does not infer topology, clinical meaning or tool defaults.
public struct PlanarPathDeformation: Sendable {
    public let center: FinitePoint2D
    public let translation: FinitePoint2D
    public let radius: Double
    public let maximumSegmentLength: Double

    public init(center: FinitePoint2D, translation: FinitePoint2D, radius: Double,
                maximumSegmentLength: Double) throws {
        guard radius.isFinite, radius > 0, maximumSegmentLength.isFinite, maximumSegmentLength > 0 else {
            throw PlanarPathDeformationError.invalidParameters
        }
        self.center = center; self.translation = translation
        self.radius = radius; self.maximumSegmentLength = maximumSegmentLength
    }

    public func applying(to points: [FinitePoint2D], closed: Bool, maximumPointCount: Int) throws -> [FinitePoint2D] {
        try Task.checkCancellation()
        guard maximumPointCount > 0, points.count >= (closed ? 3 : 2) else {
            throw PlanarPathDeformationError.invalidParameters
        }
        guard points.count <= maximumPointCount else { throw PlanarPathDeformationError.pointLimitExceeded }
        if translation == .zero { return points }
        let edgeCount = closed ? points.count : points.count - 1
        var subdivisions: [Subdivision?] = []
        var count = points.count
        // Admit all added vertices before allocating the result array.
        for index in 0..<edgeCount {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let plan = try subdivision(points[index], points[(index + 1) % points.count],
                maximumPointCount: maximumPointCount)
            let added = plan?.addedCount ?? 0
            guard added <= maximumPointCount - count else { throw PlanarPathDeformationError.pointLimitExceeded }
            count += added
            subdivisions.append(plan)
        }
        var result: [FinitePoint2D] = []
        result.reserveCapacity(count)
        for index in points.indices {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            result.append(try displaced(points[index]))
            if index < edgeCount, let plan = subdivisions[index] {
                for step in 0...plan.divisions {
                    if step.isMultiple(of: 128) { try Task.checkCancellation() }
                    if step == 0 && plan.lower == 0 { continue }
                    if step == plan.divisions && plan.upper == plan.length { continue }
                    let distance = plan.lower + (plan.upper - plan.lower) * (Double(step) / Double(plan.divisions))
                    let point = try plan.start.adding(plan.direction.scaled(by: distance))
                    result.append(try displaced(.init(x: point.x, y: point.y)))
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    private struct Subdivision {
        let start: FinitePoint3D
        let direction: FiniteVector3D
        let length: Double
        let lower: Double
        let upper: Double
        let divisions: Int
        var addedCount: Int { divisions - 1 + (lower > 0 ? 1 : 0) + (upper < length ? 1 : 0) }
    }

    private func subdivision(_ first: FinitePoint2D, _ last: FinitePoint2D,
                             maximumPointCount: Int) throws -> Subdivision? {
        let start = try spatial(first), end = try spatial(last), center = try spatial(center)
        let delta = try start.displacement(to: end)
        let length = try delta.magnitude()
        if length == 0 { return nil }
        let direction = try delta.normalized().vector
        let along = try start.displacement(to: center).dot(direction)
        let nearest = try start.adding(direction.scaled(by: along))
        let perpendicular = try nearest.displacement(to: center).magnitude()
        if perpendicular >= radius { return nil }
        let normalized = perpendicular / radius
        let half = radius * max(0, 1 - normalized * normalized).squareRoot()
        let firstIntersection = along - half, lastIntersection = along + half
        guard firstIntersection.isFinite, lastIntersection.isFinite else {
            throw PlanarPathDeformationError.nonFiniteGeometry
        }
        let lower = max(0, firstIntersection), upper = min(length, lastIntersection)
        if lower >= upper { return nil }
        let divisionCount = max(1, ((upper - lower) / maximumSegmentLength).rounded(.up))
        guard divisionCount.isFinite, divisionCount < Double(Int.max), divisionCount <= Double(maximumPointCount) else {
            throw PlanarPathDeformationError.pointLimitExceeded
        }
        return .init(start: start, direction: direction, length: length,
            lower: lower, upper: upper, divisions: Int(divisionCount))
    }

    private func displaced(_ point: FinitePoint2D) throws -> FinitePoint2D {
        let original = try spatial(point)
        let distance = try spatial(center).displacement(to: original).magnitude()
        if distance >= radius { return point }
        let fraction = 1 - distance / radius
        let weight = fraction * fraction * (3 - 2 * fraction)
        let delta = try FiniteVector3D(x: translation.x, y: translation.y, z: 0).scaled(by: weight)
        let result = try original.adding(delta)
        return try .init(x: result.x, y: result.y)
    }

    private func spatial(_ point: FinitePoint2D) throws -> FinitePoint3D { try .init(x: point.x, y: point.y, z: 0) }
}
