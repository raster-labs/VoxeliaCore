// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

/// Encloses arithmetic on represented binary64 operands. Each rounded
/// operation expands outward by an adjacent representable value. An uncertain
/// interval requests exact evaluation; its width is never a geometry tolerance.
struct OutwardInterval: Sendable {
    let lower: Double
    let upper: Double

    init(_ exact: Double) { lower = exact; upper = exact }
    private init(lower: Double, upper: Double) { self.lower = lower; self.upper = upper }

    private static let entire = Self(lower: -.infinity, upper: .infinity)
    private var isZero: Bool { lower == 0 && upper == 0 }
    private var isPoint: Bool { lower == upper }

    static func halfInteger(after value: Int) -> Self {
        let converted = Double(value)
        if value >= -(1 << 52), value < (1 << 52) { return Self(converted + 0.5) }
        let integer = Int(exactly: converted) == value ? Self(converted)
            : Self(lower: converted.nextDown, upper: converted.nextUp)
        return integer + Self(0.5)
    }

    var certifiedSign: Int? {
        if lower > 0 { return 1 }
        if upper < 0 { return -1 }
        if isZero { return 0 }
        return nil
    }

    static prefix func - (value: Self) -> Self {
        Self(lower: -value.upper, upper: -value.lower)
    }

    static func - (lhs: Self, rhs: Self) -> Self { lhs + (-rhs) }

    static func + (lhs: Self, rhs: Self) -> Self {
        if lhs.isZero { return rhs }
        if rhs.isZero { return lhs }
        if lhs.isPoint, rhs.isPoint, lhs.lower == -rhs.lower { return Self(0) }
        let lower = lhs.lower + rhs.lower
        let upper = lhs.upper + rhs.upper
        if lower.isNaN || upper.isNaN { return .entire }
        return Self(lower: lower.nextDown, upper: upper.nextUp)
    }

    static func * (lhs: Self, rhs: Self) -> Self {
        if lhs.isZero || rhs.isZero { return Self(0) }
        if lhs.isPoint, lhs.lower == 1 { return rhs }
        if rhs.isPoint, rhs.lower == 1 { return lhs }
        if lhs.isPoint, lhs.lower == -1 { return -rhs }
        if rhs.isPoint, rhs.lower == -1 { return -lhs }
        let a = lhs.lower * rhs.lower
        let b = lhs.lower * rhs.upper
        let c = lhs.upper * rhs.lower
        let d = lhs.upper * rhs.upper
        if a.isNaN || b.isNaN || c.isNaN || d.isNaN { return .entire }
        return Self(lower: min(min(a, b), min(c, d)).nextDown,
            upper: max(max(a, b), max(c, d)).nextUp)
    }
}
