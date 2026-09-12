// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum SpatialPathRefusal: String, CaseIterable, Error, Sendable {
    case invalidLimit = "VOX-SP-PATH-001"
    case insufficientPoints = "VOX-SP-PATH-002"
    case pointLimitExceeded = "VOX-SP-PATH-003"
    case degenerateSegment = "VOX-SP-PATH-004"
    case unrepresentableLength = "VOX-SP-PATH-005"
    case invalidSpacing = "VOX-SP-PATH-006"
    case stationLimitExceeded = "VOX-SP-PATH-007"
    case degenerateTangent = "VOX-SP-PATH-008"
    case ambiguousTransport = "VOX-SP-PATH-009"
}

/// One station retains its distance on the original piecewise-linear path.
/// The chord between resampled stations need not have that length at a bend.
public struct PolylineStation3D: Hashable, Sendable {
    public let point: FinitePoint3D
    public let distance: Double
}

/// An ordered path in one caller-supplied Cartesian coordinate system. Units,
/// source applicability and anatomical meaning belong to the caller. Repeated
/// neighbouring points and unrepresentable cumulative lengths refuse; points
/// are never silently removed, reordered, smoothed or snapped.
public struct Polyline3D: Hashable, Sendable {
    public let points: [FinitePoint3D]
    public let cumulativeLengths: [Double]
    public var length: Double { cumulativeLengths[cumulativeLengths.count - 1] }

    public init(points: [FinitePoint3D], maximumPointCount: Int) throws {
        try Task.checkCancellation()
        guard maximumPointCount >= 2 else { throw SpatialPathRefusal.invalidLimit }
        guard points.count >= 2 else { throw SpatialPathRefusal.insufficientPoints }
        guard points.count <= maximumPointCount else { throw SpatialPathRefusal.pointLimitExceeded }
        var cumulative = [0.0]
        cumulative.reserveCapacity(points.count)
        var total = 0.0
        for index in 1..<points.count {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let segment = try points[index - 1].displacement(to: points[index]).magnitude()
            guard segment > 0 else { throw SpatialPathRefusal.degenerateSegment }
            let next = total + segment
            guard next.isFinite, next > total else { throw SpatialPathRefusal.unrepresentableLength }
            cumulative.append(next)
            total = next
        }
        try Task.checkCancellation()
        self.points = points
        cumulativeLengths = cumulative
    }

    /// Endpoint-inclusive stations with uniform nominal arc spacing at most
    /// the requested value. Distances are evaluated from integer indices, not
    /// accumulated. Floating-point station gaps can differ by rounding; the
    /// original endpoints are retained exactly. Allocation and traversal are
    /// bounded by explicit input/output counts; no automatic coarsening occurs.
    public func stations(maximumSpacing: Double, maximumStationCount: Int) throws -> [PolylineStation3D] {
        try Task.checkCancellation()
        guard maximumStationCount >= 2 else { throw SpatialPathRefusal.invalidLimit }
        guard maximumSpacing.isFinite, maximumSpacing > 0 else { throw SpatialPathRefusal.invalidSpacing }
        let intervals = max(1, (length / maximumSpacing).rounded(.up))
        guard intervals.isFinite, let intervalCount = Int(exactly: intervals),
              intervalCount < maximumStationCount else { throw SpatialPathRefusal.stationLimitExceeded }
        guard length / Double(intervalCount) <= maximumSpacing else {
            throw SpatialPathRefusal.unrepresentableLength
        }
        return try stations(intervalCount: intervalCount)
    }

    /// Exactly the requested number of endpoint-inclusive stations. The count
    /// defines nominal arc resolution; maximumStationCount only bounds work.
    /// Do not derive this contract by rounding a reciprocal spacing request.
    public func stations(count: Int, maximumStationCount: Int) throws -> [PolylineStation3D] {
        try Task.checkCancellation()
        guard maximumStationCount >= 2, count >= 2 else { throw SpatialPathRefusal.invalidLimit }
        guard count <= maximumStationCount else { throw SpatialPathRefusal.stationLimitExceeded }
        return try stations(intervalCount: count - 1)
    }

    private func stations(intervalCount: Int) throws -> [PolylineStation3D] {
        let nominalSpacing = length / Double(intervalCount)
        // Reject precision-collapsed station schedules before reserving their
        // output, even if the caller supplies an enormous count ceiling.
        guard nominalSpacing.isFinite, nominalSpacing >= length.ulp,
              intervalCount == 1 || Double(intervalCount - 1) * nominalSpacing < length else {
            throw SpatialPathRefusal.unrepresentableLength
        }
        var result = [PolylineStation3D(point: points[0], distance: 0)]
        result.reserveCapacity(intervalCount + 1)
        var segment = 1
        for index in 1..<intervalCount {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let distance = Double(index) * nominalSpacing
            guard distance.isFinite, distance > result[result.count - 1].distance, distance < length else {
                throw SpatialPathRefusal.unrepresentableLength
            }
            while cumulativeLengths[segment] < distance {
                if segment.isMultiple(of: 128) { try Task.checkCancellation() }
                segment += 1
            }
            let start = cumulativeLengths[segment - 1]
            let fraction = (distance - start) / (cumulativeLengths[segment] - start)
            let point: FinitePoint3D
            if distance == cumulativeLengths[segment] {
                point = points[segment]
            } else {
                point = try points[segment - 1].adding(
                    points[segment - 1].displacement(to: points[segment]).scaled(by: fraction))
            }
            result.append(.init(point: point, distance: distance))
        }
        result.append(.init(point: points[points.count - 1], distance: length))
        try Task.checkCancellation()
        return result
    }
}
