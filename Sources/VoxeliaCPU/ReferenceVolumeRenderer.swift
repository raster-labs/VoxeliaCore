// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaCore
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial

public struct ReferenceMarchPlan: Hashable, Sendable {
    public static let defaultMaximumSampleCount = 65_536

    public let stepLength: Double
    public let referenceLength: Double
    public let maximumSampleCount: Int

    public init(
        stepLength: Double,
        referenceLength: Double,
        maximumSampleCount: Int = Self.defaultMaximumSampleCount
    ) throws {
        guard stepLength.isFinite, referenceLength.isFinite,
              stepLength > 0, referenceLength > 0 else {
            throw CPUContractError.nonPositiveMarchStep
        }
        guard maximumSampleCount > 0 else {
            throw CPUContractError.invalidMaximumSampleCount(maximumSampleCount)
        }
        self.stepLength = stepLength
        self.referenceLength = referenceLength
        self.maximumSampleCount = maximumSampleCount
    }

    public func sampleCount(for ray: FiniteRaySegment3D) throws -> Int {
        let quotient = ray.length / stepLength
        guard quotient.isFinite, quotient < Double(Int.max) else {
            throw CPUContractError.sampleBudgetExceeded(
                required: Int.max,
                maximum: maximumSampleCount
            )
        }
        let count = max(1, Int(quotient.rounded(.up)))
        guard count <= maximumSampleCount else {
            throw CPUContractError.sampleBudgetExceeded(
                required: count,
                maximum: maximumSampleCount
            )
        }
        return count
    }
}

/// Independent CPU description of the physical-gradient headlight so lit
/// Metal output has an oracle. The gradient is a central difference over
/// `gradientStencilRadius` voxels per side, expressed in calibrated units per
/// millimetre through the volume's spacing and axes; the normal faces the
/// camera; the shade is `0.22 + 0.72 · diffuse` plus a `0.14 · diffuse²⁴`
/// highlight, clamped. A positive `gradientConfidenceRamp` blends from the
/// unshaded material colour to the shaded colour by `smoothstep(0, ramp, |∇|)`;
/// zero is the historical hard shade wherever a gradient exists.
public struct ReferenceHeadlightPlan: Hashable, Sendable {
    public let gradientConfidenceRamp: Double
    public let gradientStencilRadius: Int

    public init(gradientConfidenceRamp: Double, gradientStencilRadius: Int) throws {
        guard gradientConfidenceRamp.isFinite, gradientConfidenceRamp >= 0,
              gradientStencilRadius >= 1, gradientStencilRadius <= 4 else {
            throw CPUContractError.invalidHeadlightPlan
        }
        self.gradientConfidenceRamp = gradientConfidenceRamp == 0 ? 0 : gradientConfidenceRamp
        self.gradientStencilRadius = gradientStencilRadius
    }
}

public enum ReferenceVolumeRenderer {
    public static func integrate(
        volume: NativeScalarVolume,
        ray: FiniteRaySegment3D,
        transferFunction: ReferenceTransferFunction,
        plan: ReferenceMarchPlan,
        headlight: ReferenceHeadlightPlan? = nil,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws -> ReferencePremultipliedRGBA {
        try region?.requireDimensions(volume.layout.dimensions)
        let sampler = try TrilinearVolumeSampler(volume: volume)
        let maskSampler = try masking.map { try RenderVolumeMaskingSampler(masking: $0) }
        let count = try plan.sampleCount(for: ray)
        var accumulated = ReferencePremultipliedRGBA.transparent
        var travelled = 0.0
        for _ in 0..<count {
            let remaining = ray.length - travelled
            let sampleLength = min(plan.stepLength, remaining)
            if sampleLength <= 0 { break }
            let point = try ray.point(atDistance: travelled + sampleLength / 2)
            if let clipping, try !clipping.contains(point) {
                travelled += sampleLength
                continue
            }
            if let region {
                let index = try sampler.voxelIndex(ofWorldPoint: point)
                if !region.contains(try FinitePoint3D(x: index.x, y: index.y, z: index.z)) {
                    travelled += sampleLength
                    continue
                }
            }
            if let maskSampler, try !maskSampler.allows(point) {
                travelled += sampleLength
                continue
            }
            if let sample = try sampler.calibratedSample(atWorldPoint: point) {
                var classified = try transferFunction.classify(sample.value)
                if let appearance = try maskSampler?.appearance(at: point) {
                    classified = try ReferenceRGBA(red: appearance.red, green: appearance.green,
                        blue: appearance.blue, opacity: appearance.opacity)
                }
                if let headlight, classified.opacity > 0.001 {
                    classified = try shade(
                        classified,
                        at: sampler.voxelIndex(ofWorldPoint: point),
                        sampler: sampler,
                        towardCamera: ray.direction,
                        headlight: headlight
                    )
                }
                let coverageAdjusted = try ReferenceRGBA(
                    red: classified.red,
                    green: classified.green,
                    blue: classified.blue,
                    opacity: classified.opacity * sample.coverage
                )
                try accumulated.composite(
                    coverageAdjusted,
                    sampleLength: sampleLength,
                    referenceLength: plan.referenceLength
                )
            }
            travelled += sampleLength
        }
        return accumulated
    }

    public static func render(
        volume: NativeScalarVolume,
        rays: ParallelRayBundle,
        columns: Int,
        rows: Int,
        transferFunction: ReferenceTransferFunction,
        plan: ReferenceMarchPlan,
        headlight: ReferenceHeadlightPlan? = nil,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws -> ReferenceImage {
        guard columns > 0, rows > 0 else {
            throw CPUContractError.invalidImageDimensions(columns: columns, rows: rows)
        }
        let expected: Int
        do {
            expected = try VoxeliaCheckedArithmetic.product(
                [columns, rows], field: "referenceImagePixelCount"
            )
        } catch {
            throw CPUContractError.invalidImageDimensions(columns: columns, rows: rows)
        }
        guard rays.rays.count == expected else {
            throw CPUContractError.rayCountMismatch(expected: expected, actual: rays.rays.count)
        }
        var pixels = [ReferencePremultipliedRGBA]()
        pixels.reserveCapacity(expected)
        for ray in rays.rays {
            pixels.append(
                try integrate(
                    volume: volume,
                    ray: ray,
                    transferFunction: transferFunction,
                    plan: plan,
                    headlight: headlight,
                    region: region,
                    clipping: clipping,
                    masking: masking
                )
            )
        }
        return try ReferenceImage(columns: columns, rows: rows, pixels: pixels)
    }

    /// Mirrors the governed shader's headlight for one contributing sample.
    /// `towardCamera` is the ray direction; the light sits at the camera, so
    /// the normal is oriented against the ray before the diffuse term.
    private static func shade(
        _ classified: ReferenceRGBA,
        at index: ContinuousVoxelIndex3D,
        sampler: TrilinearVolumeSampler,
        towardCamera rayDirection: UnitVector3D,
        headlight: ReferenceHeadlightPlan
    ) throws -> ReferenceRGBA {
        let volume = sampler.volume
        let radius = Double(headlight.gradientStencilRadius)
        let hasExclusion = volume.storedValueExclusion.lowerBound != nil
        var differences = [Double](repeating: 0, count: 3)
        for axis in 0..<3 {
            var offset = [0.0, 0.0, 0.0]
            offset[axis] = radius
            let low = try sampler.storedSample(
                at: ContinuousVoxelIndex3D(
                    x: index.x - offset[0], y: index.y - offset[1], z: index.z - offset[2]
                )
            )
            let high = try sampler.storedSample(
                at: ContinuousVoxelIndex3D(
                    x: index.x + offset[0], y: index.y + offset[1], z: index.z + offset[2]
                )
            )
            if hasExclusion {
                // Partial exclusion never yields a normal.
                guard let low, let high, low.coverage == 1, high.coverage == 1 else {
                    return classified
                }
            }
            // Outside the physical support the shader reads zero.
            let lowValue = (low?.value ?? 0) * volume.calibration.slope
            let highValue = (high?.value ?? 0) * volume.calibration.slope
            differences[axis] = highValue - lowValue
        }
        let spacing = volume.geometry.spacing
        let frame = volume.geometry.frame
        let baseline = 2 * radius
        let dx = differences[0] / (baseline * spacing.x)
        let dy = differences[1] / (baseline * spacing.y)
        let dz = differences[2] / (baseline * spacing.z)
        let gradient = try FiniteVector3D(
            x: frame.xAxis.x * dx + frame.yAxis.x * dy + frame.zAxis.x * dz,
            y: frame.xAxis.y * dx + frame.yAxis.y * dy + frame.zAxis.y * dz,
            z: frame.xAxis.z * dx + frame.yAxis.z * dy + frame.zAxis.z * dz
        )
        let magnitude = try gradient.magnitude()
        guard magnitude > 0.0001 else { return classified }
        let toward = try rayDirection.vector.scaled(by: -1)
        var normal = try gradient.scaled(by: 1 / magnitude)
        if try normal.dot(toward) < 0 {
            normal = try normal.scaled(by: -1)
        }
        let diffuse = max(try normal.dot(toward), 0)
        let specular = pow(diffuse, 24)
        func shadeChannel(_ channel: Double) -> Double {
            min(max(channel * (0.22 + 0.72 * diffuse) + 0.14 * specular, 0), 1)
        }
        let shaded = (
            shadeChannel(classified.red),
            shadeChannel(classified.green),
            shadeChannel(classified.blue)
        )
        let ramp = headlight.gradientConfidenceRamp
        guard ramp > 0 else {
            return try ReferenceRGBA(
                red: shaded.0, green: shaded.1, blue: shaded.2, opacity: classified.opacity
            )
        }
        let t = min(max(magnitude / ramp, 0), 1)
        let confidence = t * t * (3 - 2 * t)
        func mix(_ unshaded: Double, _ lit: Double) -> Double {
            unshaded + (lit - unshaded) * confidence
        }
        return try ReferenceRGBA(
            red: mix(classified.red, shaded.0),
            green: mix(classified.green, shaded.1),
            blue: mix(classified.blue, shaded.2),
            opacity: classified.opacity
        )
    }
}
