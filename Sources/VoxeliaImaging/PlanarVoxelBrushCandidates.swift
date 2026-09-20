// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

/// Forward interval projection encloses the actual rounded world-centre and
/// frame-dot arithmetic. No rounded inverse or geometric epsilon removes voxels.
struct PlanarVoxelBrushCandidates {
    let geometry: VoxelCenterGeometry
    let stroke: PlanarVoxelBrushStroke
    private let horizontal: BrushInterval
    private let vertical: BrushInterval

    init(geometry: VoxelCenterGeometry, stroke: PlanarVoxelBrushStroke) throws {
        self.geometry = geometry; self.stroke = stroke
        horizontal = try Self.bounds(stroke.points, axis: \.x, radius: stroke.radius)
        vertical = try Self.bounds(stroke.points, axis: \.y, radius: stroke.radius)
    }

    /// Depth-first z/y/x subdivision preserves the full scan's x-fastest order.
    /// At most 2*N-1 boxes are tested and stack depth is bounded by the bit widths
    /// of three positive Int dimensions. Uncertain bounds retain their candidates.
    func visit(_ body: (Int, Int, Int) throws -> Void) throws {
        let size = geometry.dimensions
        try visit(lower: .zero, upper: .init(size.x - 1, size.y - 1, size.z - 1), body)
    }

    private func visit(lower: SIMD3<Int>, upper: SIMD3<Int>,
                       _ body: (Int, Int, Int) throws -> Void) throws {
        try Task.checkCancellation()
        guard overlaps(lower: lower, upper: upper) else { return }
        guard let axis = [2, 1, 0].first(where: { lower[$0] < upper[$0] }) else {
            try body(lower.x, lower.y, lower.z)
            return
        }
        let middle = lower[axis] + (upper[axis] - lower[axis]) / 2
        var firstUpper = upper; firstUpper[axis] = middle
        var secondLower = lower; secondLower[axis] = middle + 1
        try visit(lower: lower, upper: firstUpper, body)
        try visit(lower: secondLower, upper: upper, body)
    }

    private func overlaps(lower: SIMD3<Int>, upper: SIMD3<Int>) -> Bool {
        let indices = (0..<3).map { BrushInterval(Double(lower[$0]), Double(upper[$0])) }
        let matrix = geometry.indexToWorld.rowMajor
        let world = (0..<3).map { row in
            BrushInterval(matrix[row * 4]) * indices[0] + BrushInterval(matrix[row * 4 + 1]) * indices[1]
                + BrushInterval(matrix[row * 4 + 2]) * indices[2] + BrushInterval(matrix[row * 4 + 3])
        }
        let origin = stroke.frame.origin
        let delta = [world[0] - BrushInterval(origin.x), world[1] - BrushInterval(origin.y),
                     world[2] - BrushInterval(origin.z)]
        func projected(_ axis: UnitVector3D) -> BrushInterval {
            delta[0] * BrushInterval(axis.x) + delta[1] * BrushInterval(axis.y) + delta[2] * BrushInterval(axis.z)
        }
        return projected(stroke.frame.zAxis).overlaps(BrushInterval(-stroke.halfDepth, stroke.halfDepth))
            && projected(stroke.frame.xAxis).overlaps(horizontal)
            && projected(stroke.frame.yAxis).overlaps(vertical)
    }

    private static func bounds(_ values: [FinitePoint2D], axis: KeyPath<FinitePoint2D, Double>,
                               radius: Double) throws -> BrushInterval {
        var result = BrushInterval(values[0][keyPath: axis]) + BrushInterval(-radius, radius)
        for index in 1..<values.count {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let start = BrushInterval(values[index - 1][keyPath: axis])
            let end = BrushInterval(values[index][keyPath: axis])
            // Enclose subtraction, clamped interpolation and residual rounding in
            // the membership predicate, not merely the ideal segment endpoints.
            let current = start + (BrushInterval(0, 1) * (end - start) + BrushInterval(-radius, radius))
            result = BrushInterval(min(result.lower, current.lower), max(result.upper, current.upper))
        }
        return result
    }
}

/// Each operation encloses both real and rounded binary64 results. Nonfinite or
/// indeterminate bounds are unbounded, so they can never exclude a candidate.
private struct BrushInterval {
    let lower: Double
    let upper: Double

    init(_ point: Double) { lower = point; upper = point }
    init(_ lower: Double, _ upper: Double) { self.lower = lower; self.upper = upper }

    func overlaps(_ other: Self) -> Bool { lower <= other.upper && upper >= other.lower }

    static func + (lhs: Self, rhs: Self) -> Self {
        let lower = lhs.lower + rhs.lower, upper = lhs.upper + rhs.upper
        if !lower.isFinite || !upper.isFinite { return Self(-.infinity, .infinity) }
        return Self(lower.nextDown, upper.nextUp)
    }

    static func - (lhs: Self, rhs: Self) -> Self { lhs + Self(-rhs.upper, -rhs.lower) }

    static func * (lhs: Self, rhs: Self) -> Self {
        let products = [lhs.lower * rhs.lower, lhs.lower * rhs.upper,
                        lhs.upper * rhs.lower, lhs.upper * rhs.upper]
        guard products.allSatisfy(\.isFinite), let lower = products.min(), let upper = products.max() else {
            return Self(-.infinity, .infinity)
        }
        return Self(lower.nextDown, upper.nextUp)
    }
}
