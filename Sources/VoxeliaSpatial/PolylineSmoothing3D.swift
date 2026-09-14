// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum SpatialSmoothingRefusal: String, CaseIterable, Error, Sendable {
    case invalidPassCount = "VOX-SP-SMOOTH-001"
    case unrepresentableCorner = "VOX-SP-SMOOTH-002"
}

extension Polyline3D {
    /// Endpoint-preserving Chaikin corner cutting. Each pass replaces every
    /// edge by its quarter and three-quarter points and retains both endpoints.
    /// The result has points.count * 2^passes points. The complete count is
    /// admitted before allocation; the caller's ceiling cannot change geometry.
    /// Zero passes returns this exact path. The authored path is never mutated.
    ///
    /// Distances on the returned path describe its new geometry, not arc distance
    /// on this path. Source association, units, provenance, and smoothing policy
    /// belong to the caller. No snapping or removal of collapsed segments occurs.
    public func smoothed(cornerCuttingPasses passes: Int, maximumPointCount: Int) throws -> Polyline3D {
        try Task.checkCancellation()
        guard passes >= 0 else { throw SpatialSmoothingRefusal.invalidPassCount }
        guard maximumPointCount >= 2 else { throw SpatialPathRefusal.invalidLimit }
        guard points.count <= maximumPointCount else { throw SpatialPathRefusal.pointLimitExceeded }
        var finalCount = points.count
        // Doubling bounds this loop by the width of Int even if passes is Int.max.
        for _ in 0..<passes {
            let doubled = finalCount.multipliedReportingOverflow(by: 2)
            guard !doubled.overflow, doubled.partialValue <= maximumPointCount else {
                throw SpatialPathRefusal.pointLimitExceeded
            }
            finalCount = doubled.partialValue
        }
        var result = self
        for _ in 0..<passes {
            try Task.checkCancellation()
            result = try result.cornerCuttingPass(maximumPointCount: finalCount)
        }
        try Task.checkCancellation()
        return result
    }

    private func cornerCuttingPass(maximumPointCount: Int) throws -> Polyline3D {
        var output = [points[0]]
        output.reserveCapacity(points.count * 2)
        for index in 1..<points.count {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let left = points[index - 1]
            let right = points[index]
            // Local differences preserve common large origins. Existing path
            // validation has already established a finite nonzero displacement.
            let quarter = try left.displacement(to: right).scaled(by: 0.25)
            let first = try left.adding(quarter)
            let second = try right.adding(quarter.scaled(by: -1))
            guard first != left, second != right, first != second else {
                throw SpatialSmoothingRefusal.unrepresentableCorner
            }
            output.append(first)
            output.append(second)
        }
        output.append(points[points.count - 1])
        // Reuse checked cumulative lengths, cancellation and degenerate-segment
        // refusal, including collisions across neighbouring corners.
        return try Polyline3D(points: output, maximumPointCount: maximumPointCount)
    }
}
