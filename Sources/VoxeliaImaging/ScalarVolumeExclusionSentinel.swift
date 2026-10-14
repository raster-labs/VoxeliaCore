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

/// The outcome of adopting an exclusion sentinel for a volume.
public struct ScalarVolumeExclusionSentinelAdoption: Hashable, Sendable {
    /// The volume carrying an exclusion range: the source itself when it
    /// already had one, else a derived volume sharing the source bytes.
    public let volume: NativeScalarVolume
    /// The stored value adopted as the sentinel, or nil when the source
    /// already carried an exclusion range.
    public let adoptedStoredValue: Int64?
    /// The smallest and largest stored values the scan observed.
    public let observedMinimum: Int64
    public let observedMaximum: Int64
}

/// Gives a volume without a stored-value exclusion range a sentinel it can
/// exclude with: the stored value just below the smallest observed value,
/// or just above the largest, whichever the significant-bit layout can
/// represent. The bytes are unchanged and shared; only the exclusion range
/// and the identity differ. A volume whose values fill the representable
/// range refuses rather than aliasing a real value.
public enum ScalarVolumeExclusionSentinel {
    public static func adopt(
        _ source: NativeScalarVolume,
        maximumVoxelCount: Int
    ) throws -> ScalarVolumeExclusionSentinelAdoption {
        guard source.layout.componentCount == 1 else {
            throw ImagingContractError.unsupportedExclusionLayout
        }
        let dimensions = source.layout.dimensions
        guard dimensions.voxelCount <= maximumVoxelCount else {
            throw ImagingContractError.exclusionBudgetExceeded(
                required: dimensions.voxelCount, maximum: maximumVoxelCount
            )
        }
        let codec = StoredValueCodec(source)
        let xStride = source.layout.xStrideBytes
        let yStride = source.layout.yStrideBytes
        let zStride = source.layout.zStrideBytes
        var minimum = Int64.max
        var maximum = Int64.min
        try unsafe source.storage.withUnsafeBytes { input in
            for z in 0..<dimensions.z {
                try Task.checkCancellation()
                let zOffset = z * zStride
                for y in 0..<dimensions.y {
                    var offset = zOffset + y * yStride
                    for _ in 0..<dimensions.x {
                        let value = unsafe codec.decode(input, at: offset)
                        offset += xStride
                        if value < minimum { minimum = value }
                        if value > maximum { maximum = value }
                    }
                }
            }
        }
        if source.storedValueExclusion.lowerBound != nil {
            return ScalarVolumeExclusionSentinelAdoption(
                volume: source, adoptedStoredValue: nil,
                observedMinimum: minimum, observedMaximum: maximum
            )
        }
        let bits = Int64(source.significantBits.bitsStored)
        let representableMinimum: Int64 = source.layout.encoding.isSigned ? -(Int64(1) << (bits - 1)) : 0
        let representableMaximum: Int64 = source.layout.encoding.isSigned
            ? (Int64(1) << (bits - 1)) - 1
            : (Int64(1) << bits) - 1
        let sentinel: Int64
        if minimum > representableMinimum {
            sentinel = minimum - 1
        } else if maximum < representableMaximum {
            sentinel = maximum + 1
        } else {
            throw ImagingContractError.noUnusedStoredValue
        }
        let sentinelBytes = unsafe withUnsafeBytes(of: sentinel.bigEndian) { unsafe Array($0) }
        let identity = VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain("voxelia.imaging.exclusion-sentinel.v1"),
            canonicalPayload: source.contentIdentity.bytes + sentinelBytes
        )
        let volume = try NativeScalarVolume(
            storage: source.storage,
            layout: source.layout,
            byteOrder: source.byteOrder,
            significantBits: source.significantBits,
            calibration: source.calibration,
            polarity: source.polarity,
            geometry: source.geometry,
            sourceIdentity: identity,
            storedValueExclusion: ScalarStoredValueExclusion(
                inclusiveLowerBound: sentinel, upperBound: sentinel
            )
        )
        return ScalarVolumeExclusionSentinelAdoption(
            volume: volume, adoptedStoredValue: sentinel,
            observedMinimum: minimum, observedMaximum: maximum
        )
    }
}
