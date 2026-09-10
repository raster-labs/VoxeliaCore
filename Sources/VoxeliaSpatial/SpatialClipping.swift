// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum SpatialClippingError: Error, Equatable, Sendable {
    case invalidTolerance
    case invalidPolygon
    case vertexLimitExceeded
    case arithmeticUnavailable
}

/// One closed half-space in caller-defined common coordinates and units.
/// The normal is immutable; camera movement cannot change the retained side.
public struct HalfSpace3D: Hashable, Sendable {
    public let point: FinitePoint3D
    public let normal: UnitVector3D
    public let keepsPositive: Bool
    public let boundaryTolerance: Double

    public init(point: FinitePoint3D, normal: UnitVector3D, keepsPositive: Bool,
                boundaryTolerance: Double) throws {
        guard boundaryTolerance.isFinite, boundaryTolerance >= 0 else {
            throw SpatialClippingError.invalidTolerance
        }
        self.point = point
        self.normal = normal
        self.keepsPositive = keepsPositive
        self.boundaryTolerance = boundaryTolerance == 0 ? 0 : boundaryTolerance
    }

    public func contains(_ candidate: FinitePoint3D) throws -> Bool {
        let distance = try point.displacement(to: candidate).dot(normal.vector)
        return keepsPositive ? distance >= -boundaryTolerance : distance <= boundaryTolerance
    }

    public func flipped() throws -> Self {
        try Self(point: point, normal: normal, keepsPositive: !keepsPositive, boundaryTolerance: boundaryTolerance)
    }
}

/// A simple closed polygon with an explicit edge tolerance and caller-selected
/// vertex budget. Winding may be clockwise or anticlockwise. Repeated vertices,
/// self-intersections, zero-length edges and zero-area polygons refuse.
public struct SimplePolygon2D: Hashable, Sendable {
    public let vertices: [FinitePoint2D]
    public let boundaryTolerance: Double

    public init(vertices: [FinitePoint2D], maximumVertexCount: Int, boundaryTolerance: Double) throws {
        guard maximumVertexCount >= 3, vertices.count <= maximumVertexCount else {
            throw SpatialClippingError.vertexLimitExceeded
        }
        guard vertices.count >= 3, Set(vertices).count == vertices.count else {
            throw SpatialClippingError.invalidPolygon
        }
        guard boundaryTolerance.isFinite, boundaryTolerance >= 0 else {
            throw SpatialClippingError.invalidTolerance
        }
        let anchor = vertices[0]
        var area = 0.0
        for index in vertices.indices {
            let next = (index + 1) % vertices.count
            area = try Self.finite(area + Self.cross(anchor, vertices[index], vertices[next]))
            for other in (index + 1)..<vertices.count {
                let after = (other + 1) % vertices.count
                guard next != other, after != index else { continue }
                if try Self.intersects(vertices[index], vertices[next], vertices[other], vertices[after]) {
                    throw SpatialClippingError.invalidPolygon
                }
            }
        }
        guard area != 0 else { throw SpatialClippingError.invalidPolygon }
        self.vertices = vertices
        self.boundaryTolerance = boundaryTolerance == 0 ? 0 : boundaryTolerance
    }

    /// Boundary points are inside. A prism using removeInside removes that
    /// boundary as well; complementary modes therefore have explicit semantics.
    public func contains(_ point: FinitePoint2D) throws -> Bool {
        var inside = false
        var previous = vertices[vertices.count - 1]
        for current in vertices {
            let dx = try Self.finite(current.x - previous.x)
            let dy = try Self.finite(current.y - previous.y)
            let scale = max(abs(dx), abs(dy))
            let ux = dx / scale, uy = dy / scale
            let px = try Self.finite(point.x - previous.x), py = try Self.finite(point.y - previous.y)
            let cross = try Self.finite(px * uy - py * ux)
            let distance = abs(cross) / (ux * ux + uy * uy).squareRoot()
            if distance <= boundaryTolerance,
               point.x >= min(previous.x, current.x), point.x <= max(previous.x, current.x),
               point.y >= min(previous.y, current.y), point.y <= max(previous.y, current.y) { return true }
            if (previous.y > point.y) != (current.y > point.y) {
                let fraction = try Self.finite((point.y - previous.y) / dy)
                let crossing = try Self.finite(previous.x + fraction * dx)
                if point.x < crossing { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    private static func intersects(_ a: FinitePoint2D, _ b: FinitePoint2D,
                                   _ c: FinitePoint2D, _ d: FinitePoint2D) throws -> Bool {
        let abC = try cross(a, b, c), abD = try cross(a, b, d)
        let cdA = try cross(c, d, a), cdB = try cross(c, d, b)
        func onSegment(_ point: FinitePoint2D, _ start: FinitePoint2D, _ end: FinitePoint2D) -> Bool {
            point.x >= min(start.x, end.x) && point.x <= max(start.x, end.x)
                && point.y >= min(start.y, end.y) && point.y <= max(start.y, end.y)
        }
        if abC == 0 && onSegment(c, a, b) || abD == 0 && onSegment(d, a, b)
            || cdA == 0 && onSegment(a, c, d) || cdB == 0 && onSegment(b, c, d) { return true }
        return (abC < 0) != (abD < 0) && (cdA < 0) != (cdB < 0)
    }

    private static func cross(_ a: FinitePoint2D, _ b: FinitePoint2D, _ c: FinitePoint2D) throws -> Double {
        try finite((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
    }

    private static func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw SpatialClippingError.arithmeticUnavailable }
        return value
    }
}

/// A polygon extruded along the frame's Z direction without a depth limit.
/// The orthonormal frame fixes its placement independently of a later camera.
public struct PolygonalPrism3D: Hashable, Sendable {
    public let frame: CartesianFrame3D
    public let polygon: SimplePolygon2D
    public let removesInside: Bool

    public init(frame: CartesianFrame3D, polygon: SimplePolygon2D, removesInside: Bool) {
        self.frame = frame
        self.polygon = polygon
        self.removesInside = removesInside
    }

    public func contains(_ candidate: FinitePoint3D) throws -> Bool {
        let delta = try frame.origin.displacement(to: candidate)
        let point = try FinitePoint2D(x: delta.dot(frame.xAxis.vector), y: delta.dot(frame.yAxis.vector))
        let inside = try polygon.contains(point)
        return removesInside ? !inside : inside
    }
}
