// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct RenderLinearRGBA: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let opacity: Double

    public init(red: Double, green: Double, blue: Double, opacity: Double) throws {
        let channels = [red, green, blue, opacity]
        for (index, channel) in channels.enumerated()
        where !channel.isFinite || channel < 0 || channel > 1 {
            throw RenderingContractError.transferChannelOutOfRange(index: index)
        }
        self.red = red == 0 ? 0 : red
        self.green = green == 0 ? 0 : green
        self.blue = blue == 0 ? 0 : blue
        self.opacity = opacity == 0 ? 0 : opacity
    }
}

public struct RenderTransferControlPoint: Hashable, Sendable {
    public let scalar: Double
    public let value: RenderLinearRGBA

    public init(scalar: Double, value: RenderLinearRGBA) {
        self.scalar = scalar
        self.value = value
    }
}

public struct RenderTransferFunction: Hashable, Sendable {
    public let controlPoints: [RenderTransferControlPoint]
    public let contentIdentity: VoxeliaDigest

    public init(controlPoints: [RenderTransferControlPoint]) throws {
        guard controlPoints.count >= 2 else {
            throw RenderingContractError.tooFewTransferControlPoints(
                observed: controlPoints.count
            )
        }
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.transfer-function.v1")
        )
        encoder.append(UInt64(controlPoints.count))
        for (index, point) in controlPoints.enumerated() {
            guard point.scalar.isFinite else {
                throw RenderingContractError.nonFiniteTransferControlPoint(index: index)
            }
            if index > 0, point.scalar <= controlPoints[index - 1].scalar {
                throw RenderingContractError.transferScalarsNotStrictlyIncreasing(index: index)
            }
            try encoder.append(point.scalar)
            try encoder.append(point.value.red)
            try encoder.append(point.value.green)
            try encoder.append(point.value.blue)
            try encoder.append(point.value.opacity)
        }
        self.controlPoints = controlPoints
        contentIdentity = encoder.finalize()
    }

    public func classify(_ scalar: Double) throws -> RenderLinearRGBA {
        guard scalar.isFinite else {
            throw RenderingContractError.nonFiniteClassificationScalar
        }
        guard let first = controlPoints.first, let last = controlPoints.last else {
            throw RenderingContractError.tooFewTransferControlPoints(
                observed: controlPoints.count
            )
        }
        if scalar <= first.scalar { return first.value }
        if scalar >= last.scalar { return last.value }
        var lower = 0
        var upper = controlPoints.count - 1
        while upper - lower > 1 {
            let middle = lower + (upper - lower) / 2
            if scalar < controlPoints[middle].scalar {
                upper = middle
            } else {
                lower = middle
            }
        }
        let low = controlPoints[lower]
        let high = controlPoints[upper]
        let fraction = (scalar - low.scalar) / (high.scalar - low.scalar)
        return try RenderLinearRGBA(
            red: interpolate(low.value.red, high.value.red, fraction),
            green: interpolate(low.value.green, high.value.green, fraction),
            blue: interpolate(low.value.blue, high.value.blue, fraction),
            opacity: interpolate(low.value.opacity, high.value.opacity, fraction)
        )
    }

    private func interpolate(_ low: Double, _ high: Double, _ fraction: Double) -> Double {
        if fraction == 0 { return low }
        if fraction == 1 { return high }
        return low + (high - low) * fraction
    }
}
