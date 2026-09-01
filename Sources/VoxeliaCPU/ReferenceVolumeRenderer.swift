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

public enum ReferenceVolumeRenderer {
    public static func integrate(
        volume: NativeScalarVolume,
        ray: FiniteRaySegment3D,
        transferFunction: ReferenceTransferFunction,
        plan: ReferenceMarchPlan
    ) throws -> ReferencePremultipliedRGBA {
        let sampler = try TrilinearVolumeSampler(volume: volume)
        let count = try plan.sampleCount(for: ray)
        var accumulated = ReferencePremultipliedRGBA.transparent
        var travelled = 0.0
        for _ in 0..<count {
            let remaining = ray.length - travelled
            let sampleLength = min(plan.stepLength, remaining)
            if sampleLength <= 0 { break }
            let point = try ray.point(atDistance: travelled + sampleLength / 2)
            if let sample = try sampler.calibratedSample(atWorldPoint: point) {
                let classified = try transferFunction.classify(sample.value)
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
        plan: ReferenceMarchPlan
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
                    plan: plan
                )
            )
        }
        return try ReferenceImage(columns: columns, rows: rows, pixels: pixels)
    }
}
