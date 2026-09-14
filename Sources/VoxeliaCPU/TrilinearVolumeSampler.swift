// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

import VoxeliaImaging
import VoxeliaSpatial

public struct ContinuousVoxelIndex3D: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        guard x.isFinite, y.isFinite, z.isFinite else {
            throw CPUContractError.nonFiniteVoxelCoordinate
        }
        self.x = x == 0 ? 0 : x
        self.y = y == 0 ? 0 : y
        self.z = z == 0 ? 0 : z
    }
}

/// A reconstructed scalar and the fraction of its trilinear footprint backed
/// by included source samples. Coverage is in the closed range zero through
/// one; a wholly excluded footprint is represented by a nil sample.
public struct TrilinearScalarSample: Hashable, Sendable {
    public let value: Double
    public let coverage: Double

    init(value: Double, coverage: Double) {
        self.value = value == 0 ? 0 : value
        self.coverage = coverage
    }
}

public struct TrilinearVolumeSampler: Sendable {
    public let volume: NativeScalarVolume
    public let component: Int
    private let sampler: ScalarVolumeSampler

    /// Compatibility surface for existing CPU callers. All reconstruction is
    /// owned by VoxeliaImaging; historical CPU admission errors remain stable.
    public init(volume: NativeScalarVolume, component: Int = 0) throws {
        guard component >= 0, component < volume.layout.componentCount else {
            throw CPUContractError.componentOutOfBounds(index: component, upperBound: volume.layout.componentCount)
        }
        guard volume.layout.components[component].interpretation == .scalar else {
            throw CPUContractError.componentInterpretationUnsupported
        }
        self.volume = volume
        self.component = component
        do {
            sampler = try ScalarVolumeSampler(volume: volume, component: component)
        } catch ImagingContractError.samplingTransformUnavailable {
            throw CPUContractError.worldToIndexUnavailable
        }
    }

    public func voxelIndex(ofWorldPoint point: FinitePoint3D) throws -> ContinuousVoxelIndex3D {
        let index = try sampler.voxelIndex(ofWorldPoint: point)
        return try ContinuousVoxelIndex3D(x: index.x, y: index.y, z: index.z)
    }

    public func storedValue(atWorldPoint point: FinitePoint3D) throws -> Double? {
        try storedSample(atWorldPoint: point)?.value
    }

    public func calibratedValue(atWorldPoint point: FinitePoint3D) throws -> Double? {
        try calibratedSample(atWorldPoint: point)?.value
    }

    public func storedSample(atWorldPoint point: FinitePoint3D) throws -> TrilinearScalarSample? {
        Self.compatible(try sampler.sample(atWorldPoint: point, interpolation: .linear, values: .stored))
    }

    public func calibratedSample(atWorldPoint point: FinitePoint3D) throws -> TrilinearScalarSample? {
        Self.compatible(try sampler.sample(atWorldPoint: point, interpolation: .linear, values: .calibrated))
    }

    public func storedValue(at index: ContinuousVoxelIndex3D) throws -> Double? {
        try storedSample(at: index)?.value
    }

    public func storedSample(at index: ContinuousVoxelIndex3D) throws -> TrilinearScalarSample? {
        Self.compatible(try sampler.sample(
            at: ScalarSamplingPosition(x: index.x, y: index.y, z: index.z),
            interpolation: .linear, values: .stored))
    }

    private static func compatible(_ sample: ScalarSample?) -> TrilinearScalarSample? {
        sample.map { TrilinearScalarSample(value: $0.value, coverage: $0.coverage) }
    }
}
