// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public struct ScalarSamplingPosition: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        guard x.isFinite, y.isFinite, z.isFinite else {
            throw ImagingContractError.nonFiniteSamplingCoordinate
        }
        self.x = x == 0 ? 0 : x
        self.y = y == 0 ? 0 : y
        self.z = z == 0 ? 0 : z
    }
}

/// Tie points choose the larger voxel index for nearest interpolation.
public enum ScalarInterpolation: UInt8, Hashable, Sendable {
    case nearest = 0
    case linear = 1
}

/// Pipeline replaces volume calibration; it does not apply calibration twice.
/// The creating layer owns the pipeline's correspondence to this source field.
public enum ScalarSamplingValues: Hashable, Sendable {
    case stored
    case calibrated
    case pipeline(ScalarValuePipeline)
}

/// A reconstructed scalar and the fraction of its interpolation footprint backed
/// by included source samples. Coverage is in the closed range zero through
/// one; a wholly excluded footprint is represented by a nil sample.
public struct ScalarSample: Hashable, Sendable {
    public let value: Double
    public let coverage: Double

    init(value: Double, coverage: Double) {
        self.value = value == 0 ? 0 : value
        self.coverage = coverage
    }
}

/// Per-axis nearest selection using closed half-voxel support. A nil axis is
/// outside that axis's support; the other axes remain independently available.
/// This is geometry only and does not read or classify source values.
public struct ScalarNearestVoxelIndices: Hashable, Sendable {
    public let x: Int?
    public let y: Int?
    public let z: Int?
}

/// Shared domain-neutral sampling mechanism for image reconstruction, geometric
/// probes and the CPU reference renderer. Retains existing immutable storage;
/// sampling allocates no volume, resource reservation or rendering session.
public struct ScalarVolumeSampler: Sendable {
    public let volume: NativeScalarVolume
    public let component: Int
    private let coordinates: VoxelCoordinateProjection
    private let worldNearest: NearestWorldVoxelProjection

    public init(volume: NativeScalarVolume, component: Int = 0) throws {
        guard component >= 0, component < volume.layout.componentCount else {
            throw ImagingContractError.indexOutOfBounds(
                axis: .component, index: component,
                upperBound: volume.layout.componentCount
            )
        }
        guard volume.layout.components[component].interpretation == .scalar else {
            throw ImagingContractError.samplingComponentInterpretationUnsupported
        }
        self.volume = volume
        self.component = component
        worldNearest = NearestWorldVoxelProjection(geometry: volume.geometry)
        do {
            coordinates = try VoxelCoordinateProjection(geometry: volume.geometry)
        } catch {
            throw ImagingContractError.samplingTransformUnavailable
        }
    }

    /// Returns a rounded continuous coordinate. For world-space nearest selection,
    /// sample the world point directly: rounding this coordinate may erase which
    /// side of a voxel boundary the original point occupied.
    public func voxelIndex(ofWorldPoint point: FinitePoint3D) throws -> ScalarSamplingPosition {
        let index = try coordinates.indexPosition(of: point)
        return try ScalarSamplingPosition(x: index.x, y: index.y, z: index.z)
    }

    public func nearestVoxelIndices(at index: ScalarSamplingPosition) -> ScalarNearestVoxelIndices {
        let dimensions = volume.layout.dimensions
        return ScalarNearestVoxelIndices(
            x: Self.bracket(index.x, count: dimensions.x)?.nearest,
            y: Self.bracket(index.y, count: dimensions.y)?.nearest,
            z: Self.bracket(index.z, count: dimensions.z)?.nearest)
    }

    /// Exact nearest selection for an original world point. Uses the same
    /// certified support/cell boundary order as world-space nearest sampling;
    /// a rounded continuous index is only a search hint. Interior ties choose
    /// the increasing index, and outer half-voxel boundaries are included.
    /// Axes outside support return nil independently. This geometry query reads
    /// no source values and makes no selection, tissue or source-applicability
    /// claim. The caller must bind the returned indices to the same source.
    /// Search work is bounded by the bit width of each dimension.
    public func nearestVoxelIndices(atWorldPoint point: FinitePoint3D) -> ScalarNearestVoxelIndices {
        worldNearest.indices(at: point, hint: try? coordinates.indexPosition(of: point))
    }

    /// Uses the closed physical voxel support [-0.5, count - 0.5]. Outside
    /// points return nil. The half-voxel rim extends the nearest edge centre.
    /// A value pipeline transforms included corners before interpolation;
    /// calibration is affine and applied after stored-value reconstruction.
    /// Polarity and display mapping never affect numerical samples.
    public func sample(
        atWorldPoint point: FinitePoint3D,
        interpolation: ScalarInterpolation,
        values: ScalarSamplingValues
    ) throws -> ScalarSample? {
        if interpolation == .nearest {
            let indices = nearestVoxelIndices(atWorldPoint: point)
            guard let x = indices.x, let y = indices.y, let z = indices.z else { return nil }
            return try sampleVoxel(x: x, y: y, z: z, values: values)
        }
        return try sample(at: voxelIndex(ofWorldPoint: point), interpolation: interpolation, values: values)
    }

    /// Scalar interpolation only: labels require their own typed selection
    /// contract. Positive-weight exclusions reduce coverage, never the scalar
    /// by treating missing contributors as zero. At most eight stored reads.
    public func sample(
        at index: ScalarSamplingPosition,
        interpolation: ScalarInterpolation,
        values: ScalarSamplingValues
    ) throws -> ScalarSample? {
        let dimensions = volume.layout.dimensions
        guard let x = Self.bracket(index.x, count: dimensions.x),
              let y = Self.bracket(index.y, count: dimensions.y),
              let z = Self.bracket(index.z, count: dimensions.z) else {
            return nil
        }
        let reconstructed: ScalarSample?
        switch interpolation {
        case .nearest:
            let stored = try volume.storedInteger(
                x: x.nearest, y: y.nearest, z: z.nearest, component: component)
            if let value = try includedValue(stored, values: values) {
                reconstructed = ScalarSample(value: value, coverage: 1)
            } else {
                reconstructed = nil
            }
        case .linear:
            reconstructed = try interpolate(x: x, y: y, z: z, values: values)
        }
        guard let reconstructed else { return nil }
        if case .calibrated = values {
            let result = reconstructed.value * volume.calibration.slope + volume.calibration.intercept
            guard result.isFinite else { throw ImagingContractError.nonFiniteCalibratedValue }
            return ScalarSample(value: result, coverage: reconstructed.coverage)
        }
        return reconstructed
    }

    /// Exact integer-centre read through the same exclusion and value pipeline
    /// as reconstruction. It avoids coordinate conversion and interpolation.
    public func sampleVoxel(x: Int, y: Int, z: Int, values: ScalarSamplingValues) throws -> ScalarSample? {
        let stored = try volume.storedInteger(x: x, y: y, z: z, component: component)
        guard let value = try includedValue(stored, values: values) else { return nil }
        if case .calibrated = values {
            return try ScalarSample(value: volume.calibration.apply(to: stored), coverage: 1)
        }
        return ScalarSample(value: value, coverage: 1)
    }

    private func includedValue(_ stored: Int64, values: ScalarSamplingValues) throws -> Double? {
        guard !volume.storedValueExclusion.excludes(stored) else { return nil }
        switch values {
        case .stored, .calibrated: return Double(stored)
        case .pipeline(let pipeline): return try pipeline.apply(toStoredValue: stored)
        }
    }

    private func interpolate(
        x: AxisBracket, y: AxisBracket, z: AxisBracket, values: ScalarSamplingValues
    ) throws -> ScalarSample? {
        var sum = 0.0
        var includedWeight = 0.0
        var encounteredExcludedCorner = false
        for dz in 0...1 {
            let iz = dz == 0 ? z.lower : z.upper
            let wz = dz == 0 ? z.lowerWeight : 1 - z.lowerWeight
            for dy in 0...1 {
                let iy = dy == 0 ? y.lower : y.upper
                let wy = dy == 0 ? y.lowerWeight : 1 - y.lowerWeight
                for dx in 0...1 {
                    let ix = dx == 0 ? x.lower : x.upper
                    let wx = dx == 0 ? x.lowerWeight : 1 - x.lowerWeight
                    let weight = wx * wy * wz
                    guard weight > 0 else { continue }
                    let stored = try volume.storedInteger(x: ix, y: iy, z: iz, component: component)
                    guard let value = try includedValue(stored, values: values) else {
                        encounteredExcludedCorner = true
                        continue
                    }
                    sum += value * weight
                    includedWeight += weight
                }
            }
        }
        guard includedWeight > 0 else { return nil }
        guard sum.isFinite else { throw ImagingContractError.nonFiniteSampleValue }
        if !encounteredExcludedCorner {
            return ScalarSample(value: sum, coverage: 1)
        }
        let result = sum / includedWeight
        guard result.isFinite else { throw ImagingContractError.nonFiniteSampleValue }
        return ScalarSample(value: sum / includedWeight, coverage: min(max(includedWeight, 0), 1))
    }

    private struct AxisBracket {
        let lower: Int
        let upper: Int
        let lowerWeight: Double
        let nearest: Int
    }

    private static func bracket(_ value: Double, count: Int) -> AxisBracket? {
        let last = Double(count - 1)
        guard value >= -0.5, value <= last + 0.5 else { return nil }
        let centered = min(max(value, 0), last)
        let lower = Int(centered.rounded(.down))
        if lower == count - 1 {
            return AxisBracket(lower: lower, upper: lower, lowerWeight: 1, nearest: lower)
        }
        return AxisBracket(
            lower: lower,
            upper: lower + 1,
            lowerWeight: 1 - (centered - Double(lower)),
            nearest: Int(centered.rounded(.toNearestOrAwayFromZero))
        )
    }
}
