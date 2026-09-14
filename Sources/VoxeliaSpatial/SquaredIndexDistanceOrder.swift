// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

/// Exact order of spacing-weighted squared index distances. Callers provide
/// nonnegative indices and finite positive scales. No world-origin subtraction
/// or rounded accumulated distance determines the nearest site.
package enum SquaredIndexDistanceOrder {
    /// Conservative transient limb-payload bound for this fixed-degree predicate:
    /// six products of a binary64 scale and an Int displacement, squared and summed.
    /// Each exact intermediate has fewer than 128 UInt64 limbs. No grid-sized work.
    package static let maximumScratchBytes = 65_536

    package static func compare(_ first: SIMD3<Int>, _ second: SIMD3<Int>,
                                at point: SIMD3<Int>, scale: SIMD3<Double>) -> Int {
        // Integer conversion is exact in the common range. Larger indices go
        // directly to the existing exact dyadic arithmetic, never a rounded hint.
        if allExactlyConvertible(first), allExactlyConvertible(second), allExactlyConvertible(point) {
            let difference = bounds(first, at: point, scale: scale) - bounds(second, at: point, scale: scale)
            if let sign = difference.certifiedSign { return sign }
        }
        return (exact(first, at: point, scale: scale) - exact(second, at: point, scale: scale)).sign
    }

    private static func allExactlyConvertible(_ value: SIMD3<Int>) -> Bool {
        (0..<3).allSatisfy { Int(exactly: Double(value[$0])) == value[$0] }
    }

    private static func bounds(_ site: SIMD3<Int>, at point: SIMD3<Int>, scale: SIMD3<Double>) -> OutwardInterval {
        var sum = OutwardInterval(0)
        for axis in 0..<3 {
            let displacement = (OutwardInterval(Double(site[axis])) - OutwardInterval(Double(point[axis])))
                * OutwardInterval(scale[axis])
            sum = sum + displacement * displacement
        }
        return sum
    }

    private static func exact(_ site: SIMD3<Int>, at point: SIMD3<Int>, scale: SIMD3<Double>) -> ExactBinary {
        var sum = ExactBinary.zero
        for axis in 0..<3 {
            let displacement = (ExactBinary(site[axis]) - ExactBinary(point[axis])) * ExactBinary(scale[axis])
            sum = sum + displacement * displacement
        }
        return sum
    }
}
