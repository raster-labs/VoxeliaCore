// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

/// Internal dyadic arithmetic for fixed-degree geometric predicates. Values
/// are signed integers times powers of two; no decimal conversion or division
/// rounds them. The usual case fits in UInt128 without allocating limb storage.
/// The frame predicate has a fixed expression degree over finite binary64
/// operands and Int indices, bounding its largest temporary below 128 limbs.
struct ExactBinary: Sendable {
    private enum Magnitude: Sendable {
        case small(UInt128)
        case wide([UInt64])
    }

    let sign: Int
    private let exponent: Int
    private let magnitude: Magnitude

    static let zero = ExactBinary(0)
    static let half = ExactBinary(0.5)

    init(_ value: Double) {
        let bits = value.bitPattern
        let storedExponent = Int((bits >> 52) & 0x7ff)
        let fraction = bits & 0x000f_ffff_ffff_ffff
        let mantissa = storedExponent == 0 ? fraction : fraction | (1 << 52)
        self.init(sign: bits >> 63 == 0 ? 1 : -1,
            exponent: storedExponent == 0 ? -1074 : storedExponent - 1075,
            small: UInt128(mantissa))
    }

    init(_ value: Int) {
        self.init(sign: value < 0 ? -1 : 1, exponent: 0, small: UInt128(value.magnitude))
    }

    private init(sign: Int, exponent: Int, small: UInt128) {
        if small == 0 {
            self.sign = 0
            self.exponent = 0
            magnitude = .small(0)
        } else {
            let shift = small.trailingZeroBitCount
            self.sign = sign
            self.exponent = exponent + shift
            magnitude = .small(small >> shift)
        }
    }

    private init(sign: Int, exponent: Int, words: [UInt64]) {
        var limbs = words
        var exponent = exponent
        while limbs.last == 0 { limbs.removeLast() }
        if limbs.isEmpty {
            self = .zero
            return
        }
        while limbs.first == 0 {
            limbs.removeFirst()
            exponent += 64
        }
        let shift = limbs[0].trailingZeroBitCount
        if shift > 0 {
            for index in limbs.indices {
                let next = index + 1 < limbs.count ? limbs[index + 1] : 0
                limbs[index] = (limbs[index] >> shift) | (next << (64 - shift))
            }
            exponent += shift
            while limbs.last == 0 { limbs.removeLast() }
        }
        if limbs.count <= 2 {
            let high = limbs.count == 2 ? UInt128(limbs[1]) << 64 : 0
            self.init(sign: sign, exponent: exponent, small: UInt128(limbs[0]) | high)
        } else {
            self.init(sign: sign, exponent: exponent, magnitude: .wide(limbs))
        }
    }

    private init(sign: Int, exponent: Int, magnitude: Magnitude) {
        self.sign = sign
        self.exponent = exponent
        self.magnitude = magnitude
    }

    static prefix func - (value: Self) -> Self {
        Self(sign: -value.sign, exponent: value.exponent, magnitude: value.magnitude)
    }

    static func - (lhs: Self, rhs: Self) -> Self { lhs + (-rhs) }

    static func + (lhs: Self, rhs: Self) -> Self {
        if lhs.sign == 0 { return rhs }
        if rhs.sign == 0 { return lhs }
        let common = min(lhs.exponent, rhs.exponent)
        let leftShift = lhs.exponent - common
        let rightShift = rhs.exponent - common
        if case .small(let left) = lhs.magnitude, case .small(let right) = rhs.magnitude,
            128 - left.leadingZeroBitCount + leftShift < 128,
            128 - right.leadingZeroBitCount + rightShift < 128 {
            let a = left << leftShift
            let b = right << rightShift
            if lhs.sign == rhs.sign {
                return Self(sign: lhs.sign, exponent: common, small: a + b)
            }
            return a >= b
                ? Self(sign: lhs.sign, exponent: common, small: a - b)
                : Self(sign: rhs.sign, exponent: common, small: b - a)
        }
        let a = lhs.words(shiftedBy: leftShift)
        let b = rhs.words(shiftedBy: rightShift)
        if lhs.sign == rhs.sign {
            return Self(sign: lhs.sign, exponent: common, words: adding(a, b))
        }
        return magnitudeOrder(a, b) >= 0
            ? Self(sign: lhs.sign, exponent: common, words: subtracting(a, b))
            : Self(sign: rhs.sign, exponent: common, words: subtracting(b, a))
    }

    static func * (lhs: Self, rhs: Self) -> Self {
        if lhs.sign == 0 || rhs.sign == 0 { return .zero }
        let exponent = lhs.exponent + rhs.exponent
        if case .small(let a) = lhs.magnitude, case .small(let b) = rhs.magnitude,
            a.leadingZeroBitCount + b.leadingZeroBitCount >= 128 {
            return Self(sign: lhs.sign * rhs.sign, exponent: exponent, small: a * b)
        }
        let a = lhs.words(shiftedBy: 0)
        let b = rhs.words(shiftedBy: 0)
        var result = [UInt64](repeating: 0, count: a.count + b.count)
        for i in a.indices {
            var carry: UInt128 = 0
            for j in b.indices {
                // One limb product plus the accumulated limb and carry is at
                // most (2^64-1)^2 + 2*(2^64-1), exactly UInt128.max.
                let product = UInt128(a[i]) * UInt128(b[j]) + UInt128(result[i + j]) + carry
                result[i + j] = UInt64(truncatingIfNeeded: product)
                carry = product >> 64
            }
            result[i + b.count] = UInt64(carry)
        }
        return Self(sign: lhs.sign * rhs.sign, exponent: exponent, words: result)
    }

    private func words(shiftedBy shift: Int) -> [UInt64] {
        let original: [UInt64]
        switch magnitude {
        case .small(let value):
            original = value >> 64 == 0 ? [UInt64(value)]
                : [UInt64(truncatingIfNeeded: value), UInt64(value >> 64)]
        case .wide(let value): original = value
        }
        if shift == 0 { return original }
        let whole = shift / 64
        let part = shift % 64
        var output = [UInt64](repeating: 0, count: original.count + whole + (part == 0 ? 0 : 1))
        for index in original.indices {
            output[index + whole] |= original[index] << part
            if part > 0 { output[index + whole + 1] |= original[index] >> (64 - part) }
        }
        while output.last == 0 { output.removeLast() }
        return output
    }

    private static func magnitudeOrder(_ lhs: [UInt64], _ rhs: [UInt64]) -> Int {
        if lhs.count != rhs.count { return lhs.count < rhs.count ? -1 : 1 }
        for index in lhs.indices.reversed() where lhs[index] != rhs[index] {
            return lhs[index] < rhs[index] ? -1 : 1
        }
        return 0
    }

    private static func adding(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var output = [UInt64]()
        var carry: UInt128 = 0
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? UInt128(lhs[index]) : 0
            let b = index < rhs.count ? UInt128(rhs[index]) : 0
            let sum = a + b + carry
            output.append(UInt64(truncatingIfNeeded: sum))
            carry = sum >> 64
        }
        if carry != 0 { output.append(UInt64(carry)) }
        return output
    }

    private static func subtracting(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
        var output = [UInt64]()
        var borrow: UInt64 = 0
        for index in lhs.indices {
            let b = index < rhs.count ? rhs[index] : 0
            let (partial, firstBorrow) = lhs[index].subtractingReportingOverflow(b)
            let (value, secondBorrow) = partial.subtractingReportingOverflow(borrow)
            output.append(value)
            borrow = firstBorrow || secondBorrow ? 1 : 0
        }
        return output
    }
}
