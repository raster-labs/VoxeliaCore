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

/// Consumer-supplied policy for `ScalarVolumeSupportExclusion`. Every value
/// is in the volume's calibrated units or in voxels of the field it is
/// applied to; Core defines none of them.
public struct ScalarVolumeSupportExclusionPolicy: Hashable, Sendable {
    /// Voxels whose calibrated value is at or above this threshold are
    /// candidate structure; voxels below it are never touched.
    public let calibratedThreshold: Double
    /// Voxels at or above this calibrated value are dense. The component
    /// with the most dense voxels is the primary structure and is always
    /// retained, as is every component with at least
    /// `minimumDenseVoxelCount` dense voxels.
    public let calibratedDenseThreshold: Double
    public let minimumDenseVoxelCount: Int
    /// A component is excluded only if it touches at least this many
    /// distinct faces of the field (1...6): support structure spans the
    /// field; an isolated object inside it touches none.
    public let minimumBoundaryFaces: Int
    /// Largest share of candidate voxels an exclusion may remove, in (0, 1];
    /// above it the exclusion declines and the field stays untouched.
    public let maximumExcludedFraction: Double
    public let contentIdentity: VoxeliaDigest

    public init(
        calibratedThreshold: Double,
        calibratedDenseThreshold: Double,
        minimumDenseVoxelCount: Int,
        minimumBoundaryFaces: Int,
        maximumExcludedFraction: Double
    ) throws {
        guard calibratedThreshold.isFinite,
              calibratedDenseThreshold.isFinite,
              calibratedDenseThreshold >= calibratedThreshold,
              minimumDenseVoxelCount >= 1,
              minimumBoundaryFaces >= 1, minimumBoundaryFaces <= 6,
              maximumExcludedFraction.isFinite,
              maximumExcludedFraction > 0,
              maximumExcludedFraction <= 1 else {
            throw ImagingContractError.invalidExclusionPolicy
        }
        self.calibratedThreshold = calibratedThreshold
        self.calibratedDenseThreshold = calibratedDenseThreshold
        self.minimumDenseVoxelCount = minimumDenseVoxelCount
        self.minimumBoundaryFaces = minimumBoundaryFaces
        self.maximumExcludedFraction = maximumExcludedFraction
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.support-exclusion-policy.v1")
        )
        try encoder.append(calibratedThreshold)
        try encoder.append(calibratedDenseThreshold)
        encoder.append(UInt64(minimumDenseVoxelCount))
        encoder.append(UInt64(minimumBoundaryFaces))
        try encoder.append(maximumExcludedFraction)
        contentIdentity = encoder.finalize()
    }
}

/// Why an exclusion left the field untouched.
public enum ScalarVolumeSupportExclusionDecline: String, Hashable, Sendable {
    /// The volume carries no stored-value exclusion range to write.
    case noExclusionSentinel
    /// The field is too small for structure to be told from support.
    case fieldTooSmall
    /// No candidate voxel reaches the threshold.
    case noCandidate
    /// No component holds the minimum count of dense voxels.
    case noDenseAnchor
    /// Nothing qualifies for exclusion.
    case nothingToExclude
    /// The qualifying exclusion would remove more than the permitted share.
    case excludedShareAboveBound
}

/// Per-component facts of one exclusion, in voxels of the field.
public struct ScalarVolumeSupportExclusionReport: Hashable, Sendable {
    public let includedVoxelCount: Int
    public let candidateVoxelCount: Int
    public let componentCount: Int
    public let primaryVoxelCount: Int
    public let primaryDenseVoxelCount: Int
    public let retainedComponentCount: Int
    public let excludedComponentCount: Int
    public let excludedVoxelCount: Int
    public let largestExcludedVoxelCount: Int
    /// The stored value adopted as the exclusion sentinel because the source
    /// carried none; nil when the source's own range was written.
    public let adoptedSentinelStoredValue: Int64?

    /// Share of the candidate voxels the exclusion removed (or would have).
    public var excludedFraction: Double {
        candidateVoxelCount > 0 ? Double(excludedVoxelCount) / Double(candidateVoxelCount) : 0
    }
}

/// The outcome of one exclusion: the field with support written to the
/// sentinel, or the untouched source with the reason it was left alone.
public enum ScalarVolumeSupportExclusionOutcome: Hashable, Sendable {
    case applied(NativeScalarVolume, ScalarVolumeSupportExclusionReport)
    case declined(ScalarVolumeSupportExclusionDecline, ScalarVolumeSupportExclusionReport)

    public var volume: NativeScalarVolume? {
        if case .applied(let volume, _) = self { return volume }
        return nil
    }

    public var report: ScalarVolumeSupportExclusionReport {
        switch self {
        case .applied(_, let report), .declined(_, let report): report
        }
    }
}

/// Excludes support structure from a presentation field: among the
/// 26-connected components of included voxels at or above the threshold, a
/// component is written to the volume's stored-value exclusion sentinel only
/// if it is not the primary structure (the component with the most dense
/// voxels), holds fewer dense voxels than the minimum, and touches the field
/// boundary on at least the minimum number of faces. Voxels below the threshold are never
/// touched; layout, encoding, geometry, calibration, polarity and the
/// exclusion range are unchanged.
public enum ScalarVolumeSupportExclusion {
    public static let minimumFieldExtent = 8

    /// - Parameter adoptingSentinelWhenNeeded: when the source carries no
    ///   stored-value exclusion range and structure qualifies for exclusion,
    ///   adopt an unused stored value as the sentinel
    ///   (`ScalarVolumeExclusionSentinel`) instead of declining; a source
    ///   with nothing to exclude is never changed.
    public static func exclude(
        _ source: NativeScalarVolume,
        policy: ScalarVolumeSupportExclusionPolicy,
        maximumVoxelCount: Int,
        adoptingSentinelWhenNeeded: Bool = false
    ) throws -> ScalarVolumeSupportExclusionOutcome {
        guard source.layout.componentCount == 1 else {
            throw ImagingContractError.unsupportedExclusionLayout
        }
        let dimensions = source.layout.dimensions
        let voxelCount = dimensions.voxelCount
        guard voxelCount <= maximumVoxelCount, voxelCount < Int(Int32.max) else {
            throw ImagingContractError.exclusionBudgetExceeded(
                required: voxelCount, maximum: maximumVoxelCount
            )
        }
        let empty = ScalarVolumeSupportExclusionReport(
            includedVoxelCount: 0, candidateVoxelCount: 0, componentCount: 0,
            primaryVoxelCount: 0, primaryDenseVoxelCount: 0, retainedComponentCount: 0,
            excludedComponentCount: 0, excludedVoxelCount: 0, largestExcludedVoxelCount: 0,
            adoptedSentinelStoredValue: nil
        )
        guard source.storedValueExclusion.lowerBound != nil || adoptingSentinelWhenNeeded else {
            return .declined(.noExclusionSentinel, empty)
        }
        guard dimensions.x >= Self.minimumFieldExtent,
              dimensions.y >= Self.minimumFieldExtent,
              dimensions.z >= Self.minimumFieldExtent else {
            return .declined(.fieldTooSmall, empty)
        }
        let calibration = source.calibration
        let storedThreshold = (policy.calibratedThreshold - calibration.intercept) / calibration.slope
        let storedDense = (policy.calibratedDenseThreshold - calibration.intercept) / calibration.slope
        guard storedThreshold.isFinite, storedDense.isFinite else {
            throw ImagingContractError.invalidExclusionPolicy
        }
        let codec = StoredValueCodec(source)
        let exclusion = source.storedValueExclusion
        let hasExclusion = exclusion.lowerBound != nil && exclusion.upperBound != nil
        let exclusionLower = exclusion.lowerBound ?? 0
        let exclusionUpper = exclusion.upperBound ?? -1
        let slopePositive = calibration.slope > 0
        let xStride = source.layout.xStrideBytes
        let yStride = source.layout.yStrideBytes
        let zStride = source.layout.zStrideBytes
        // Per voxel: bit 0 candidate, bit 1 dense.
        var flags = [UInt8](repeating: 0, count: voxelCount)
        var includedCount = 0
        var candidateCount = 0
        try unsafe source.storage.withUnsafeBytes { input in
            for z in 0..<dimensions.z {
                try Task.checkCancellation()
                let zOffset = z * zStride
                for y in 0..<dimensions.y {
                    var offset = zOffset + y * yStride
                    let rowIndex = (z * dimensions.y + y) * dimensions.x
                    for x in 0..<dimensions.x {
                        let value = unsafe codec.decode(input, at: offset)
                        offset += xStride
                        if hasExclusion, value >= exclusionLower, value <= exclusionUpper { continue }
                        includedCount += 1
                        let stored = Double(value)
                        let reaches = slopePositive ? stored >= storedThreshold : stored <= storedThreshold
                        guard reaches else { continue }
                        candidateCount += 1
                        let dense = slopePositive ? stored >= storedDense : stored <= storedDense
                        flags[rowIndex + x] = dense ? 3 : 1
                    }
                }
            }
        }
        guard candidateCount > 0 else {
            return .declined(.noCandidate, ScalarVolumeSupportExclusionReport(
                includedVoxelCount: includedCount, candidateVoxelCount: 0, componentCount: 0,
                primaryVoxelCount: 0, primaryDenseVoxelCount: 0, retainedComponentCount: 0,
                excludedComponentCount: 0, excludedVoxelCount: 0, largestExcludedVoxelCount: 0,
                adoptedSentinelStoredValue: nil
            ))
        }
        // 26-connected labelling with per-component size, dense count and
        // the set of field faces it touches, discovering contiguous X-row spans
        // so interior runs do not redundantly scan 27 neighbours per voxel.
        var labels = [Int32](repeating: 0, count: voxelCount)
        var sizes = [Int]()
        var denseCounts = [Int]()
        var faces = [UInt8]()
        var queue = [Int32]()
        queue.reserveCapacity(1 << 14)
        let nx = dimensions.x
        let ny = dimensions.y
        let nz = dimensions.z
        let plane = nx * ny
        for seed in 0..<voxelCount where flags[seed] != 0 && labels[seed] == 0 {
            let label = Int32(sizes.count + 1)
            var size = 0
            var dense = 0
            var touched: UInt8 = 0
            queue.removeAll(keepingCapacity: true)
            func discoverSpan(from startSeed: Int) -> Int {
                let row = (startSeed / nx) * nx
                var first = startSeed
                while first > row, flags[first - 1] != 0, labels[first - 1] == 0 {
                    first -= 1
                }
                var last = startSeed
                while last + 1 < row + nx, flags[last + 1] != 0, labels[last + 1] == 0 {
                    last += 1
                }
                for index in first...last {
                    labels[index] = label
                    size += 1
                    if flags[index] & 2 != 0 { dense += 1 }
                }
                let y = (startSeed / nx) % ny
                let z = startSeed / plane
                if first == row { touched |= 1 }
                if last == row + nx - 1 { touched |= 2 }
                if y == 0 { touched |= 4 }
                if y == ny - 1 { touched |= 8 }
                if z == 0 { touched |= 16 }
                if z == nz - 1 { touched |= 32 }
                queue.append(Int32(first))
                return last
            }
            _ = discoverSpan(from: seed)
            var head = 0
            while head < queue.count {
                if head & 0x3FFF == 0 { try Task.checkCancellation() }
                let spanStart = Int(queue[head])
                head += 1
                let x = spanStart % nx
                let y = (spanStart / nx) % ny
                let z = spanStart / plane
                let rowStart = spanStart - x
                var spanEnd = spanStart
                while spanEnd + 1 < rowStart + nx, labels[spanEnd + 1] == label {
                    spanEnd += 1
                }
                let lowerX = max(0, x - 1)
                let upperX = min(nx - 1, (spanEnd - rowStart) + 1)
                for dz in -1...1 {
                    let nzIndex = z + dz
                    if nzIndex < 0 || nzIndex >= nz { continue }
                    for dy in -1...1 where dy != 0 || dz != 0 {
                        let nyIndex = y + dy
                        if nyIndex < 0 || nyIndex >= ny { continue }
                        let neighbourRow = (nzIndex * ny + nyIndex) * nx
                        var column = lowerX
                        while column <= upperX {
                            let neighbour = neighbourRow + column
                            if flags[neighbour] != 0, labels[neighbour] == 0 {
                                column = discoverSpan(from: neighbour) - neighbourRow + 1
                            } else {
                                column += 1
                            }
                        }
                    }
                }
            }
            sizes.append(size)
            denseCounts.append(dense)
            faces.append(touched)
        }
        let componentCount = sizes.count
        var primary = 0
        for component in 1..<componentCount where denseCounts[component] > denseCounts[primary] {
            primary = component
        }
        let primaryDense = denseCounts[primary]
        let primarySize = sizes[primary]
        func report(
            retained: Int, excludedComponents: Int, excludedVoxels: Int, largestExcluded: Int,
            adopted: Int64? = nil
        ) -> ScalarVolumeSupportExclusionReport {
            ScalarVolumeSupportExclusionReport(
                includedVoxelCount: includedCount, candidateVoxelCount: candidateCount,
                componentCount: componentCount, primaryVoxelCount: primarySize,
                primaryDenseVoxelCount: primaryDense, retainedComponentCount: retained,
                excludedComponentCount: excludedComponents, excludedVoxelCount: excludedVoxels,
                largestExcludedVoxelCount: largestExcluded,
                adoptedSentinelStoredValue: adopted
            )
        }
        guard primaryDense >= policy.minimumDenseVoxelCount else {
            return .declined(.noDenseAnchor, report(
                retained: componentCount, excludedComponents: 0, excludedVoxels: 0, largestExcluded: 0
            ))
        }
        var excludedComponent = [Bool](repeating: false, count: componentCount)
        var excludedVoxels = 0
        var excludedComponents = 0
        var largestExcluded = 0
        for component in 0..<componentCount where component != primary {
            let touchedFaces = faces[component].nonzeroBitCount
            let qualifies = denseCounts[component] < policy.minimumDenseVoxelCount
                && touchedFaces >= policy.minimumBoundaryFaces
            if qualifies {
                excludedComponent[component] = true
                excludedVoxels += sizes[component]
                excludedComponents += 1
                largestExcluded = max(largestExcluded, sizes[component])
            }
        }
        let analysis = report(
            retained: componentCount - excludedComponents,
            excludedComponents: excludedComponents,
            excludedVoxels: excludedVoxels,
            largestExcluded: largestExcluded
        )
        guard excludedComponents > 0 else {
            return .declined(.nothingToExclude, analysis)
        }
        guard analysis.excludedFraction <= policy.maximumExcludedFraction else {
            return .declined(.excludedShareAboveBound, analysis)
        }
        // The sentinel: the source's own range, or one adopted now that
        // structure qualifies; a source whose values fill the range declines.
        let written: NativeScalarVolume
        let sentinel: Int64
        var adopted: Int64?
        if let own = source.storedValueExclusion.lowerBound {
            written = source
            sentinel = own
        } else {
            do {
                let adoption = try ScalarVolumeExclusionSentinel.adopt(
                    source, maximumVoxelCount: maximumVoxelCount
                )
                guard let value = adoption.adoptedStoredValue else {
                    return .declined(.noExclusionSentinel, analysis)
                }
                written = adoption.volume
                sentinel = value
                adopted = value
            } catch ImagingContractError.noUnusedStoredValue {
                return .declined(.noExclusionSentinel, analysis)
            }
        }
        let facts = report(
            retained: componentCount - excludedComponents,
            excludedComponents: excludedComponents,
            excludedVoxels: excludedVoxels,
            largestExcluded: largestExcluded,
            adopted: adopted
        )
        var output = [UInt8](repeating: 0, count: source.layout.byteCount)
        try unsafe source.storage.withUnsafeBytes { input in
            try unsafe output.withUnsafeMutableBufferPointer { destination in
                guard let inputBase = input.baseAddress,
                      let outputBase = destination.baseAddress else {
                    throw ImagingContractError.unsupportedExclusionLayout
                }
                unsafe outputBase.update(from: inputBase, count: source.layout.byteCount)
                for z in 0..<nz {
                    try Task.checkCancellation()
                    let zOffset = z * zStride
                    for y in 0..<ny {
                        let rowOffset = zOffset + y * yStride
                        let rowIndex = (z * ny + y) * nx
                        for x in 0..<nx {
                            let label = Int(labels[rowIndex + x])
                            guard label > 0, excludedComponent[label - 1] else { continue }
                            unsafe codec.encode(
                                sentinel, into: destination,
                                at: rowOffset + x * xStride
                            )
                        }
                    }
                }
            }
        }
        let identity = VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain("voxelia.imaging.support-exclusion.v1"),
            canonicalPayload: written.contentIdentity.bytes + policy.contentIdentity.bytes
        )
        let volume = try NativeScalarVolume(
            storage: ImmutableByteStorage(
                adopting: output,
                budget: ByteStorageBudget(maximumBytes: source.layout.byteCount)
            ),
            layout: source.layout,
            byteOrder: source.byteOrder,
            significantBits: source.significantBits,
            calibration: source.calibration,
            polarity: source.polarity,
            geometry: source.geometry,
            sourceIdentity: identity,
            storedValueExclusion: written.storedValueExclusion
        )
        return .applied(volume, facts)
    }
}

/// Decodes and encodes one stored value of a single-component volume with
/// its significant-bit layout, sign and byte order.
struct StoredValueCodec {
    let bytesPerValue: Int
    let bitsStored: Int
    let lowBit: UInt16
    let mask: UInt16
    let signBit: UInt16
    let signExtendOffset: Int64
    let littleEndian: Bool

    init(_ volume: NativeScalarVolume) {
        bytesPerValue = volume.layout.encoding.bytesPerComponent
        bitsStored = volume.significantBits.bitsStored
        lowBit = UInt16(volume.significantBits.highBit + 1 - bitsStored)
        mask = UInt16((UInt32(1) << UInt32(bitsStored)) - 1)
        signBit = volume.layout.encoding.isSigned ? (UInt16(1) << UInt16(bitsStored - 1)) : 0
        signExtendOffset = Int64(1) << Int64(bitsStored)
        littleEndian = volume.byteOrder == .littleEndian
    }

    @inline(__always)
    @unsafe
    func decode(_ input: UnsafeBufferPointer<UInt8>, at offset: Int) -> Int64 {
        let raw: UInt16
        if bytesPerValue == 1 {
            raw = unsafe UInt16(input[offset])
        } else {
            let first = unsafe UInt16(input[offset])
            let second = unsafe UInt16(input[offset + 1])
            raw = littleEndian ? first | (second << 8) : (first << 8) | second
        }
        let significant = (raw >> lowBit) & mask
        if significant & signBit != 0 {
            return Int64(significant) - signExtendOffset
        }
        return Int64(significant)
    }

    @inline(__always)
    @unsafe
    func encode(_ value: Int64, into bytes: UnsafeMutableBufferPointer<UInt8>, at offset: Int) {
        let twos = value < 0 ? UInt16(truncatingIfNeeded: value) : UInt16(value)
        let significant = (twos & mask) << lowBit
        if bytesPerValue == 1 {
            unsafe bytes[offset] = UInt8(truncatingIfNeeded: significant)
        } else if littleEndian {
            unsafe bytes[offset] = UInt8(truncatingIfNeeded: significant)
            unsafe bytes[offset + 1] = UInt8(truncatingIfNeeded: significant >> 8)
        } else {
            unsafe bytes[offset] = UInt8(truncatingIfNeeded: significant >> 8)
            unsafe bytes[offset + 1] = UInt8(truncatingIfNeeded: significant)
        }
    }
}
