// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

package enum FrameCoordinateAxis: Int, Sendable { case x, y, z }

/// Orders a represented world point against a scaled half-integer coordinate
/// in the original frame. It does not round an inverse-transformed coordinate
/// before deciding a side. This is geometric order, not image interpolation.
package struct CartesianFrameCoordinateOrder: Sendable {
    private let origin: FinitePoint3D
    private let cofactors: [[ExactBinary]]
    private let bounds: [[OutwardInterval]]
    private let determinant: ExactBinary
    private let determinantBounds: OutwardInterval

    package init(frame: CartesianFrame3D) {
        origin = frame.origin
        let axes = [frame.xAxis, frame.yAxis, frame.zAxis]
        let exact = axes.map { [ExactBinary($0.x), ExactBinary($0.y), ExactBinary($0.z)] }
        let intervals = axes.map { [OutwardInterval($0.x), OutwardInterval($0.y), OutwardInterval($0.z)] }
        cofactors = [cross(exact[1], exact[2]), cross(exact[2], exact[0]), cross(exact[0], exact[1])]
        bounds = [cross(intervals[1], intervals[2]), cross(intervals[2], intervals[0]), cross(intervals[0], intervals[1])]
        determinant = dot(exact[0], cofactors[0])
        determinantBounds = dot(intervals[0], bounds[0])
    }

    package func coordinate(of point: FinitePoint3D, axis: FrameCoordinateAxis) -> FrameCoordinateOrderQuery {
        let row = bounds[axis.rawValue]
        let x = OutwardInterval(point.x) - OutwardInterval(origin.x)
        let y = OutwardInterval(point.y) - OutwardInterval(origin.y)
        let z = OutwardInterval(point.z) - OutwardInterval(origin.z)
        return FrameCoordinateOrderQuery(point: point, origin: origin,
            coefficients: cofactors[axis.rawValue], numeratorBounds: row[0] * x + row[1] * y + row[2] * z,
            determinant: determinant, determinantBounds: determinantBounds)
    }
}

/// Query-local exact fallback is reused across support and cell comparisons.
/// No mutable cache or source sample is shared between concurrent queries.
package struct FrameCoordinateOrderQuery: Sendable {
    private let point: FinitePoint3D
    private let origin: FinitePoint3D
    private let coefficients: [ExactBinary]
    private let numeratorBounds: OutwardInterval
    private let determinant: ExactBinary
    private let determinantBounds: OutwardInterval
    private var exactNumerator: ExactBinary?

    fileprivate init(point: FinitePoint3D, origin: FinitePoint3D, coefficients: [ExactBinary],
        numeratorBounds: OutwardInterval, determinant: ExactBinary, determinantBounds: OutwardInterval) {
        self.point = point
        self.origin = origin
        self.coefficients = coefficients
        self.numeratorBounds = numeratorBounds
        self.determinant = determinant
        self.determinantBounds = determinantBounds
    }

    /// Compares the local coordinate with (integer + 1/2) * scale. Scale must
    /// be finite; Imaging supplies its already-validated voxel spacing.
    package mutating func compareToHalfInteger(after integer: Int, scale: Double) -> Int {
        let boundary = OutwardInterval.halfInteger(after: integer) * OutwardInterval(scale)
        let difference = numeratorBounds - boundary * determinantBounds
        if let sign = difference.certifiedSign { return sign * determinant.sign }
        let numerator: ExactBinary
        if let cached = exactNumerator {
            numerator = cached
        } else {
            numerator = coefficients[0] * (ExactBinary(point.x) - ExactBinary(origin.x))
                + coefficients[1] * (ExactBinary(point.y) - ExactBinary(origin.y))
                + coefficients[2] * (ExactBinary(point.z) - ExactBinary(origin.z))
            exactNumerator = numerator
        }
        let exactBoundary = (ExactBinary(integer) + .half) * ExactBinary(scale)
        return (numerator - exactBoundary * determinant).sign * determinant.sign
    }
}

private protocol FrameOrderArithmetic {
    static func + (lhs: Self, rhs: Self) -> Self
    static func - (lhs: Self, rhs: Self) -> Self
    static func * (lhs: Self, rhs: Self) -> Self
}
extension ExactBinary: FrameOrderArithmetic {}
extension OutwardInterval: FrameOrderArithmetic {}

private func cross<T: FrameOrderArithmetic>(_ lhs: [T], _ rhs: [T]) -> [T] {
    [lhs[1] * rhs[2] - lhs[2] * rhs[1],
        lhs[2] * rhs[0] - lhs[0] * rhs[2],
        lhs[0] * rhs[1] - lhs[1] * rhs[0]]
}

private func dot<T: FrameOrderArithmetic>(_ lhs: [T], _ rhs: [T]) -> T {
    lhs[0] * rhs[0] + lhs[1] * rhs[1] + lhs[2] * rhs[2]
}
