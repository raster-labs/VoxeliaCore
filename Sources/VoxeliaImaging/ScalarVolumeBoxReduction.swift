// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaCore
import VoxeliaSpatial
import VoxeliaStorage

/// Integer box-reduction factors per axis. One keeps an axis unchanged.
public struct ScalarVolumeReductionFactors: Hashable, Sendable {
    public static let maximumFactor = 8
    public static let identity = ScalarVolumeReductionFactors(uncheckedX: 1, y: 1, z: 1)

    public let x: Int
    public let y: Int
    public let z: Int

    public init(x: Int, y: Int, z: Int) throws {
        for (axis, value) in [(VolumeAxis.x, x), (.y, y), (.z, z)] {
            guard value >= 1, value <= Self.maximumFactor else {
                throw ImagingContractError.invalidReductionFactor(axis: axis, value: value)
            }
        }
        self.x = x
        self.y = y
        self.z = z
    }

    private init(uncheckedX x: Int, y: Int, z: Int) {
        self.x = x
        self.y = y
        self.z = z
    }

    public var isIdentity: Bool { x == 1 && y == 1 && z == 1 }

    /// Smallest voxel extent every reduced axis keeps: two voxels, the least
    /// any consumer can sample trilinearly.
    public static let minimumReducedExtent = 2

    /// The factor per axis that brings its spacing nearest to `targetSpacing`,
    /// never below one, never above the maximum, and never so large that the
    /// axis would keep fewer than `minimumReducedExtent` voxels: a 0.527 mm
    /// axis and a 1.0 mm target give two, a 0.3 mm axis gives three, a 0.75 mm
    /// axis one, and a two-voxel axis always one.
    public static func nearest(
        toTargetSpacing targetSpacing: Double,
        for spacing: VoxelSpacing3D,
        dimensions: VolumeDimensions
    ) throws -> ScalarVolumeReductionFactors {
        guard targetSpacing.isFinite, targetSpacing > 0 else {
            throw ImagingContractError.invalidReductionTarget(value: targetSpacing)
        }
        func factor(_ axisSpacing: Double, _ extent: Int) -> Int {
            let ratio = (targetSpacing / axisSpacing).rounded(.toNearestOrAwayFromZero)
            guard ratio.isFinite else { return 1 }
            let extentLimit = max(1, extent / Self.minimumReducedExtent)
            return max(1, min(Double(Self.maximumFactor), Double(extentLimit), ratio)).toInt
        }
        return try ScalarVolumeReductionFactors(
            x: factor(spacing.x, dimensions.x),
            y: factor(spacing.y, dimensions.y),
            z: factor(spacing.z, dimensions.z)
        )
    }
}

extension Double {
    fileprivate var toInt: Int { Int(self) }
}

/// Reduces a single-component scalar volume by integer factors per axis with
/// an exact box average in the stored-value domain.
///
/// Every output voxel is the rounded mean of the source voxels it covers;
/// partial blocks at the far edges average the voxels that exist. Excluded
/// stored values never contribute: an output voxel is excluded when fewer
/// than half of its block's voxels are included. The voxel-centre geometry is
/// preserved exactly (spacing scales by the factor and the first centre moves
/// half a block inward); calibration, polarity, bit layout and exclusion are
/// carried unchanged, so any consumer reads the reduced field through the same
/// value semantics as the source. The result carries an identity that binds
/// the source content and the factors.
public enum ScalarVolumeBoxReduction {
    public static func reduce(
        _ source: NativeScalarVolume,
        by factors: ScalarVolumeReductionFactors,
        maximumByteCount: Int
    ) throws -> NativeScalarVolume {
        if factors.isIdentity { return source }
        guard source.layout.componentCount == 1 else {
            throw ImagingContractError.unsupportedReductionLayout
        }
        let sourceDimensions = source.layout.dimensions
        let outputDimensions = try VolumeDimensions(
            x: (sourceDimensions.x + factors.x - 1) / factors.x,
            y: (sourceDimensions.y + factors.y - 1) / factors.y,
            z: (sourceDimensions.z + factors.z - 1) / factors.z
        )
        let outputLayout = try ContiguousVolumeLayout(
            dimensions: outputDimensions,
            encoding: source.layout.encoding,
            components: source.layout.components
        )
        guard outputLayout.byteCount <= maximumByteCount else {
            throw ImagingContractError.reductionBudgetExceeded(
                required: outputLayout.byteCount, maximum: maximumByteCount
            )
        }
        var output = [UInt8](repeating: 0, count: outputLayout.byteCount)
        try unsafe filter(
            source: source,
            output: &output,
            outputDimensions: outputDimensions,
            factors: factors
        )
        let frame = source.geometry.frame
        let spacing = source.geometry.spacing
        let shiftX = Double(factors.x - 1) * 0.5 * spacing.x
        let shiftY = Double(factors.y - 1) * 0.5 * spacing.y
        let shiftZ = Double(factors.z - 1) * 0.5 * spacing.z
        let origin = try FinitePoint3D(
            x: frame.origin.x + frame.xAxis.x * shiftX + frame.yAxis.x * shiftY + frame.zAxis.x * shiftZ,
            y: frame.origin.y + frame.xAxis.y * shiftX + frame.yAxis.y * shiftY + frame.zAxis.y * shiftZ,
            z: frame.origin.z + frame.xAxis.z * shiftX + frame.yAxis.z * shiftY + frame.zAxis.z * shiftZ
        )
        let geometry = try VoxelCenterGeometry(
            dimensions: outputDimensions,
            origin: origin,
            xDirection: frame.xAxis,
            yDirection: frame.yAxis,
            zDirection: frame.zAxis,
            spacing: VoxelSpacing3D(
                x: spacing.x * Double(factors.x),
                y: spacing.y * Double(factors.y),
                z: spacing.z * Double(factors.z)
            ),
            requiring: frame.handedness
        )
        let identity = VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain("voxelia.imaging.box-reduction.v1"),
            canonicalPayload: source.contentIdentity.bytes
                + [UInt8(factors.x), UInt8(factors.y), UInt8(factors.z)]
        )
        return try NativeScalarVolume(
            storage: ImmutableByteStorage(
                adopting: output,
                budget: ByteStorageBudget(maximumBytes: maximumByteCount)
            ),
            layout: outputLayout,
            byteOrder: source.byteOrder,
            significantBits: source.significantBits,
            calibration: source.calibration,
            polarity: source.polarity,
            geometry: geometry,
            sourceIdentity: identity,
            storedValueExclusion: source.storedValueExclusion
        )
    }

    @unsafe
    private static func filter(
        source: NativeScalarVolume,
        output: inout [UInt8],
        outputDimensions: VolumeDimensions,
        factors: ScalarVolumeReductionFactors
    ) throws {
        let sourceDimensions = source.layout.dimensions
        let bytesPerValue = source.layout.encoding.bytesPerComponent
        let xStride = source.layout.xStrideBytes
        let yStride = source.layout.yStrideBytes
        let zStride = source.layout.zStrideBytes
        let exclusion = source.storedValueExclusion
        let hasExclusion = exclusion.lowerBound != nil && exclusion.upperBound != nil
        let exclusionLower = exclusion.lowerBound ?? 0
        let exclusionUpper = exclusion.upperBound ?? -1
        let excludedFallback = exclusion.lowerBound ?? 0
        let bitsStored = source.significantBits.bitsStored
        let lowBit = source.significantBits.highBit + 1 - bitsStored
        let lowBitShift = UInt16(lowBit)
        let mask = UInt16((UInt32(1) << UInt32(bitsStored)) - 1)
        let signBit = source.layout.encoding.isSigned ? (UInt16(1) << UInt16(bitsStored - 1)) : 0
        let signExtendOffset = Int64(1) << Int64(bitsStored)
        let encodeMask = (UInt64(1) << UInt64(bitsStored)) - 1
        let encodeLowBit = UInt64(lowBit)
        let littleEndian = source.byteOrder == .littleEndian

        try unsafe source.storage.withUnsafeBytes { input in
            try unsafe output.withUnsafeMutableBufferPointer { destination in
                for outputZ in 0..<outputDimensions.z {
                    try Task.checkCancellation()
                    let z0 = outputZ * factors.z
                    let z1 = min(sourceDimensions.z, z0 + factors.z)
                    for outputY in 0..<outputDimensions.y {
                        let y0 = outputY * factors.y
                        let y1 = min(sourceDimensions.y, y0 + factors.y)
                        let outputRowBase = (outputZ * outputDimensions.y + outputY) * outputDimensions.x
                        for outputX in 0..<outputDimensions.x {
                            let x0 = outputX * factors.x
                            let x1 = min(sourceDimensions.x, x0 + factors.x)
                            var sum: Int64 = 0
                            var included = 0
                            let total = (z1 - z0) * (y1 - y0) * (x1 - x0)
                            let xBaseOffset = x0 * xStride
                            for z in z0..<z1 {
                                let zOffset = z * zStride + xBaseOffset
                                for y in y0..<y1 {
                                    var offset = zOffset + y * yStride
                                    for _ in x0..<x1 {
                                        let raw: UInt16
                                        if bytesPerValue == 1 {
                                            raw = unsafe UInt16(input[offset])
                                        } else {
                                            let first = unsafe UInt16(input[offset])
                                            let second = unsafe UInt16(input[offset + 1])
                                            raw = littleEndian
                                                ? first | (second << 8)
                                                : (first << 8) | second
                                        }
                                        let significant = (raw >> lowBitShift) & mask
                                        let value = (significant & signBit != 0)
                                            ? (Int64(significant) - signExtendOffset)
                                            : Int64(significant)
                                        if !hasExclusion || value < exclusionLower || value > exclusionUpper {
                                            sum += value
                                            included += 1
                                        }
                                        offset += xStride
                                    }
                                }
                            }
                            let hasCoverage = !hasExclusion
                                ? included > 0
                                : included * 2 >= total
                            let value = hasCoverage
                                ? Int64((Double(sum) / Double(included)).rounded())
                                : excludedFallback
                            unsafe encode(
                                value,
                                into: destination,
                                at: (outputRowBase + outputX) * bytesPerValue,
                                encodeMask: encodeMask,
                                encodeLowBit: encodeLowBit,
                                bytesPerValue: bytesPerValue,
                                littleEndian: littleEndian
                            )
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    @unsafe
    private static func encode(
        _ value: Int64,
        into bytes: UnsafeMutableBufferPointer<UInt8>,
        at offset: Int,
        encodeMask: UInt64,
        encodeLowBit: UInt64,
        bytesPerValue: Int,
        littleEndian: Bool
    ) {
        let encoded = (UInt64(bitPattern: value) & encodeMask) << encodeLowBit
        if bytesPerValue == 1 {
            unsafe bytes[offset] = UInt8(truncatingIfNeeded: encoded)
        } else {
            let low = UInt8(truncatingIfNeeded: encoded)
            let high = UInt8(truncatingIfNeeded: encoded >> 8)
            if littleEndian {
                unsafe bytes[offset] = low
                unsafe bytes[offset + 1] = high
            } else {
                unsafe bytes[offset] = high
                unsafe bytes[offset + 1] = low
            }
        }
    }
}
