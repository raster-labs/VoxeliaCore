// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

public struct ReferenceRGBA: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let opacity: Double

    public init(red: Double, green: Double, blue: Double, opacity: Double) throws {
        let values = [red, green, blue, opacity]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else {
            throw CPUContractError.transferChannelOutOfRange(index: 0)
        }
        self.red = red == 0 ? 0 : red
        self.green = green == 0 ? 0 : green
        self.blue = blue == 0 ? 0 : blue
        self.opacity = opacity == 0 ? 0 : opacity
    }
}

public struct ReferenceTransferControlPoint: Hashable, Sendable {
    public let scalar: Double
    public let value: ReferenceRGBA

    public init(scalar: Double, value: ReferenceRGBA) {
        self.scalar = scalar
        self.value = value
    }
}

public struct ReferenceTransferFunction: Hashable, Sendable {
    public let controlPoints: [ReferenceTransferControlPoint]

    public init(controlPoints: [ReferenceTransferControlPoint]) throws {
        guard controlPoints.count >= 2 else {
            throw CPUContractError.tooFewTransferControlPoints(observed: controlPoints.count)
        }
        for (index, point) in controlPoints.enumerated() {
            guard point.scalar.isFinite else {
                throw CPUContractError.nonFiniteTransferControlPoint(index: index)
            }
            if index > 0, point.scalar <= controlPoints[index - 1].scalar {
                throw CPUContractError.transferScalarsNotStrictlyIncreasing(index: index)
            }
        }
        self.controlPoints = controlPoints
    }

    public func classify(_ scalar: Double) throws -> ReferenceRGBA {
        guard scalar.isFinite else { throw CPUContractError.nonFiniteClassificationScalar }
        guard let first = controlPoints.first, let last = controlPoints.last else {
            throw CPUContractError.tooFewTransferControlPoints(observed: controlPoints.count)
        }
        if scalar <= first.scalar { return first.value }
        if scalar >= last.scalar { return last.value }

        var lowerIndex = 0
        var upperIndex = controlPoints.count - 1
        while upperIndex - lowerIndex > 1 {
            let middle = lowerIndex + (upperIndex - lowerIndex) / 2
            if scalar < controlPoints[middle].scalar {
                upperIndex = middle
            } else {
                lowerIndex = middle
            }
        }
        let lower = controlPoints[lowerIndex]
        let upper = controlPoints[upperIndex]
        let fraction = (scalar - lower.scalar) / (upper.scalar - lower.scalar)
        return try ReferenceRGBA(
            red: Self.interpolate(lower.value.red, upper.value.red, fraction),
            green: Self.interpolate(lower.value.green, upper.value.green, fraction),
            blue: Self.interpolate(lower.value.blue, upper.value.blue, fraction),
            opacity: Self.interpolate(lower.value.opacity, upper.value.opacity, fraction)
        )
    }

    private static func interpolate(_ lower: Double, _ upper: Double, _ fraction: Double) -> Double {
        if fraction == 0 { return lower }
        if fraction == 1 { return upper }
        return lower + (upper - lower) * fraction
    }
}
