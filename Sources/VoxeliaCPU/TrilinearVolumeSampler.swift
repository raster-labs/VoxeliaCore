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

public struct TrilinearVolumeSampler: Sendable {
    public let volume: NativeScalarVolume
    public let component: Int
    private let worldToIndex: AffineTransform3D

    public init(volume: NativeScalarVolume, component: Int = 0) throws {
        guard component >= 0, component < volume.layout.componentCount else {
            throw CPUContractError.componentOutOfBounds(
                index: component,
                upperBound: volume.layout.componentCount
            )
        }
        guard volume.layout.components[component].interpretation == .scalar else {
            throw CPUContractError.componentInterpretationUnsupported
        }
        self.volume = volume
        self.component = component
        do {
            worldToIndex = try volume.geometry.indexToWorld.inverted()
        } catch {
            throw CPUContractError.worldToIndexUnavailable
        }
    }

    public func voxelIndex(ofWorldPoint point: FinitePoint3D) throws -> ContinuousVoxelIndex3D {
        let index = try worldToIndex.transform(point)
        return try ContinuousVoxelIndex3D(x: index.x, y: index.y, z: index.z)
    }

    public func storedValue(atWorldPoint point: FinitePoint3D) throws -> Double? {
        try storedValue(at: voxelIndex(ofWorldPoint: point))
    }

    public func calibratedValue(atWorldPoint point: FinitePoint3D) throws -> Double? {
        guard let stored = try storedValue(atWorldPoint: point) else { return nil }
        let result = stored * volume.calibration.slope + volume.calibration.intercept
        guard result.isFinite else { throw ImagingContractError.nonFiniteCalibratedValue }
        return result == 0 ? 0 : result
    }

    /// Samples the continuous reconstruction on the closed physical voxel
    /// support `[-0.5, count - 0.5]` for every axis. The half-voxel rim uses
    /// the nearest edge centre; interior values use a fixed-order trilinear
    /// blend. Values beyond physical support return nil and are never clamped.
    public func storedValue(at index: ContinuousVoxelIndex3D) throws -> Double? {
        let dimensions = volume.layout.dimensions
        guard let x = Self.bracket(index.x, count: dimensions.x),
              let y = Self.bracket(index.y, count: dimensions.y),
              let z = Self.bracket(index.z, count: dimensions.z) else {
            return nil
        }

        var sum = 0.0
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
                    if weight != 0 {
                        sum += Double(
                            try volume.storedInteger(
                                x: ix, y: iy, z: iz, component: component
                            )
                        ) * weight
                    }
                }
            }
        }
        return sum == 0 ? 0 : sum
    }

    private struct AxisBracket {
        let lower: Int
        let upper: Int
        let lowerWeight: Double
    }

    private static func bracket(_ value: Double, count: Int) -> AxisBracket? {
        let last = Double(count - 1)
        guard value >= -0.5, value <= last + 0.5 else { return nil }
        let centered = min(max(value, 0), last)
        let lower = Int(centered.rounded(.down))
        if lower == count - 1 {
            return AxisBracket(lower: lower, upper: lower, lowerWeight: 1)
        }
        return AxisBracket(
            lower: lower,
            upper: lower + 1,
            lowerWeight: 1 - (centered - Double(lower))
        )
    }
}
