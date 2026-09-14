// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

import Foundation

public struct ReferencePremultipliedRGBA: Hashable, Sendable {
    public private(set) var red: Double
    public private(set) var green: Double
    public private(set) var blue: Double
    public private(set) var opacity: Double

    public static let transparent = ReferencePremultipliedRGBA(
        uncheckedRed: 0, green: 0, blue: 0, opacity: 0
    )

    private init(uncheckedRed red: Double, green: Double, blue: Double, opacity: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    public mutating func composite(
        _ classified: ReferenceRGBA,
        sampleLength: Double,
        referenceLength: Double
    ) throws {
        guard sampleLength.isFinite, referenceLength.isFinite,
              sampleLength > 0, referenceLength > 0 else {
            throw CPUContractError.nonPositiveMarchStep
        }
        let correctedOpacity: Double
        if classified.opacity == 1 {
            correctedOpacity = 1
        } else {
            correctedOpacity = 1 - pow(1 - classified.opacity, sampleLength / referenceLength)
        }
        let weight = (1 - opacity) * correctedOpacity
        red += weight * classified.red
        green += weight * classified.green
        blue += weight * classified.blue
        opacity += weight
    }
}

public enum ReferenceDisplayEncoding {
    public static func sRGB8(fromLinear component: Double) -> UInt8 {
        let encoded = sRGB(fromLinear: component)
        return UInt8(min(max((encoded * 255).rounded(.toNearestOrEven), 0), 255))
    }

    static func sRGB(fromLinear component: Double) -> Double {
        let clamped = min(max(component, 0), 1)
        return clamped <= 0.003_130_8
            ? 12.92 * clamped
            : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }

    public static func rgba8(_ pixel: ReferencePremultipliedRGBA) -> [UInt8] {
        [
            sRGB8(fromLinear: pixel.red),
            sRGB8(fromLinear: pixel.green),
            sRGB8(fromLinear: pixel.blue),
            UInt8(min(max((pixel.opacity * 255).rounded(.toNearestOrEven), 0), 255)),
        ]
    }
}
