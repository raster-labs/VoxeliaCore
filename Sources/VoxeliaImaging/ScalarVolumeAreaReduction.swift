// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial
import VoxeliaStorage

/// An area mean along one spatial axis. Source and output cell boundaries
/// cover the same world-space interval, including fractional reduction ratios.
///
/// Weights are exact integer overlaps in a common coordinate system: a source
/// cell spans outputCount units and an output cell spans sourceCount units.
/// Included stored integers are averaged with ties away from zero. Excluded
/// samples contribute no weight; less than half valid support stays excluded.
/// An included mean that aliases the exclusion range refuses instead of
/// silently changing validity. Calibration is carried unchanged, not applied.
///
/// The byte budget bounds newly allocated output storage. Identity extent
/// returns the original storage without allocation. Cancellation is checked
/// before work and at bounded intervals. No axis, extent or Medical policy is
/// selected by this operator.
public enum ScalarVolumeAreaReduction {
    public static func reduce(
        _ source: NativeScalarVolume,
        along axis: VolumeAxis,
        to outputCount: Int,
        maximumByteCount: Int
    ) throws -> NativeScalarVolume {
        try Task.checkCancellation()
        guard axis != .component else {
            throw ImagingContractError.invalidAreaReductionAxis
        }
        guard source.layout.componentCount == 1,
              source.layout.components[0].interpretation == .scalar else {
            throw ImagingContractError.unsupportedReductionLayout
        }
        let dimensions = source.layout.dimensions
        let inputCount: Int
        let innerCount: Int
        let outerCount: Int
        let outputDimensions: VolumeDimensions
        switch axis {
        case .x:
            inputCount = dimensions.x
            innerCount = 1
            outerCount = dimensions.y * dimensions.z
        case .y:
            inputCount = dimensions.y
            innerCount = dimensions.x
            outerCount = dimensions.z
        case .z:
            inputCount = dimensions.z
            innerCount = dimensions.x * dimensions.y
            outerCount = 1
        case .component:
            throw ImagingContractError.invalidAreaReductionAxis
        }
        guard outputCount > 0, outputCount <= inputCount else {
            throw ImagingContractError.invalidAreaReductionExtent(
                source: inputCount, requested: outputCount)
        }
        guard maximumByteCount >= 0 else {
            throw ImagingContractError.reductionBudgetExceeded(required: 0, maximum: maximumByteCount)
        }
        if outputCount == inputCount { return source }
        // Bound both interval coordinates and every possible signed weighted
        // sum before allocation, including the widest native stored-value range.
        let (_, overlapOverflow) = inputCount.multipliedReportingOverflow(by: outputCount)
        let maximumMagnitude = (Int64(1) << source.significantBits.bitsStored) - 1
        let (_, sumOverflow) = Int64(inputCount).multipliedReportingOverflow(by: maximumMagnitude)
        guard !overlapOverflow, !sumOverflow else {
            throw ImagingContractError.areaReductionArithmeticOverflow
        }
        outputDimensions = try VolumeDimensions(
            x: axis == .x ? outputCount : dimensions.x,
            y: axis == .y ? outputCount : dimensions.y,
            z: axis == .z ? outputCount : dimensions.z
        )
        let outputLayout = try ContiguousVolumeLayout(
            dimensions: outputDimensions,
            encoding: source.layout.encoding,
            components: source.layout.components
        )
        guard outputLayout.byteCount <= maximumByteCount else {
            throw ImagingContractError.reductionBudgetExceeded(
                required: outputLayout.byteCount, maximum: maximumByteCount)
        }
        // Validate geometry before allocating or performing sample work.
        let geometry = try outputGeometry(
            source.geometry, dimensions: outputDimensions, axis: axis,
            ratio: Double(inputCount) / Double(outputCount)
        )
        var bytes = [UInt8](repeating: 0, count: outputLayout.byteCount)
        try unsafe writeReducedSamples(
            source: source, output: &bytes,
            inputCount: inputCount, outputCount: outputCount,
            innerCount: innerCount, outerCount: outerCount
        )
        try Task.checkCancellation()
        var operation = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.area-reduction.v1"))
        operation.append(source.contentIdentity)
        operation.append(UInt64(axis == .x ? 0 : axis == .y ? 1 : 2))
        operation.append(UInt64(outputCount))
        let provenance = VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain("voxelia.imaging.area-reduction-source.v1"),
            canonicalPayload: operation.finalize().bytes
        )
        return try NativeScalarVolume(
            storage: ImmutableByteStorage(
                adopting: bytes, budget: ByteStorageBudget(maximumBytes: maximumByteCount)),
            layout: outputLayout,
            byteOrder: source.byteOrder,
            significantBits: source.significantBits,
            calibration: source.calibration,
            polarity: source.polarity,
            geometry: geometry,
            sourceIdentity: provenance,
            storedValueExclusion: source.storedValueExclusion
        )
    }

    private static func outputGeometry(
        _ source: VoxelCenterGeometry,
        dimensions: VolumeDimensions,
        axis: VolumeAxis,
        ratio: Double
    ) throws -> VoxelCenterGeometry {
        let basis = source.frame
        let direction = axis == .x ? basis.xAxis : axis == .y ? basis.yAxis : basis.zAxis
        let oldSpacing = axis == .x ? source.spacing.x : axis == .y ? source.spacing.y : source.spacing.z
        let shift = (ratio - 1) * oldSpacing / 2
        return try VoxelCenterGeometry(
            dimensions: dimensions,
            origin: FinitePoint3D(
                x: basis.origin.x + direction.x * shift,
                y: basis.origin.y + direction.y * shift,
                z: basis.origin.z + direction.z * shift),
            xDirection: basis.xAxis, yDirection: basis.yAxis, zDirection: basis.zAxis,
            spacing: VoxelSpacing3D(
                x: source.spacing.x * (axis == .x ? ratio : 1),
                y: source.spacing.y * (axis == .y ? ratio : 1),
                z: source.spacing.z * (axis == .z ? ratio : 1)),
            requiring: basis.handedness
        )
    }

    @unsafe
    private static func writeReducedSamples(
        source: NativeScalarVolume,
        output: inout [UInt8],
        inputCount: Int,
        outputCount: Int,
        innerCount: Int,
        outerCount: Int
    ) throws {
        if source.layout.encoding.bytesPerComponent == 4 {
            try unsafe writeReducedSamples(
                source: source, output: &output, inputCount: inputCount,
                outputCount: outputCount, innerCount: innerCount, outerCount: outerCount,
                scalar: IntegerStorageCodec<UInt32>(source))
        } else {
            try unsafe writeReducedSamples(
                source: source, output: &output, inputCount: inputCount,
                outputCount: outputCount, innerCount: innerCount, outerCount: outerCount,
                scalar: IntegerStorageCodec<UInt16>(source))
        }
    }

    // Specialize storage width once per operation so wider source support does
    // not add branches or widen the established 8/16-bit sample loop.
    @unsafe
    private static func writeReducedSamples<Word: FixedWidthInteger & UnsignedInteger>(
        source: NativeScalarVolume,
        output: inout [UInt8],
        inputCount: Int,
        outputCount: Int,
        innerCount: Int,
        outerCount: Int,
        scalar: IntegerStorageCodec<Word>
    ) throws {
        let exclusion = source.storedValueExclusion
        let emptyValue = exclusion.lowerBound.map { max($0, scalar.minimum) }
        let totalWeight = Int64(inputCount)
        try unsafe source.storage.withUnsafeBytes { input in
            try unsafe output.withUnsafeMutableBufferPointer { destination in
                var processedSamples: UInt = 0
                for out in 0..<outputCount {
                    try Task.checkCancellation()
                    let start = out * inputCount
                    let end = (out + 1) * inputCount
                    let first = start / outputCount
                    let last = (end - 1) / outputCount
                    let firstOverlap = Int64(min(end, (first + 1) * outputCount) - start)
                    let lastOverlap = Int64(end - max(start, last * outputCount))
                    let interiorOverlap = Int64(outputCount)
                    let axisStrideBytes = innerCount * scalar.byteCount
                    for outer in 0..<outerCount {
                        let firstInputByte = (outer * inputCount + first) * axisStrideBytes
                        let outputRowByte = (outer * outputCount + out) * axisStrideBytes
                        for inner in 0..<innerCount {
                            var inputByte = firstInputByte + inner * scalar.byteCount
                            var sum: Int64 = 0
                            var weight: Int64 = 0
                            for index in first...last {
                                processedSamples &+= 1
                                if processedSamples & 4095 == 0 {
                                    try Task.checkCancellation()
                                }
                                let overlap = index == first ? firstOverlap
                                    : index == last ? lastOverlap : interiorOverlap
                                let value = unsafe scalar.read(input, offset: inputByte)
                                // The admitted layout bounds every read; the last
                                // increment is never dereferenced. The preflight
                                // bound also proves weighted sums cannot overflow.
                                inputByte &+= axisStrideBytes
                                if !exclusion.excludes(value) {
                                    sum &+= value &* overlap
                                    weight &+= overlap
                                }
                            }
                            let value: Int64
                            if weight == 0 || weight * 2 < totalWeight {
                                guard let emptyValue,
                                      emptyValue <= scalar.maximum,
                                      exclusion.excludes(emptyValue) else {
                                    throw ImagingContractError.areaReductionExclusionNotRepresentable
                                }
                                value = emptyValue
                            } else {
                                let magnitude = sum.magnitude
                                let divisor = UInt64(weight)
                                let rounded = magnitude / divisor
                                    + (magnitude % divisor * 2 >= divisor ? 1 : 0)
                                value = sum < 0 ? -Int64(rounded) : Int64(rounded)
                                guard !exclusion.excludes(value) else {
                                    throw ImagingContractError.areaReductionIncludedMeanExcluded
                                }
                            }
                            let offset = outputRowByte + inner * scalar.byteCount
                            unsafe scalar.write(value, to: destination, offset: offset)
                        }
                    }
                }
            }
        }
    }
}

/// Storage mechanics shared by this operator's read/write loops. Geometry,
/// layout and arithmetic are admitted before either unchecked buffer is used.
private struct IntegerStorageCodec<Word: FixedWidthInteger & UnsignedInteger> {
    let byteCount: Int
    let shift: Word
    let mask: Word
    let modulus: Int64
    let signed: Bool
    let littleEndian: Bool
    let minimum: Int64
    let maximum: Int64

    init(_ source: NativeScalarVolume) {
        byteCount = source.layout.encoding.bytesPerComponent
        shift = Word(source.significantBits.lowBit)
        modulus = Int64(1) << source.significantBits.bitsStored
        mask = Word(modulus - 1)
        signed = source.layout.encoding.isSigned
        littleEndian = source.byteOrder == .littleEndian
        minimum = signed ? -(modulus / 2) : 0
        maximum = signed ? modulus / 2 - 1 : modulus - 1
    }

    @unsafe
    @inline(__always)
    func read(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> Int64 {
        var bits = unsafe Word(bytes[offset])
        if MemoryLayout<Word>.size == 4 {
            let b = unsafe Word(bytes[offset + 1])
            let c = unsafe Word(bytes[offset + 2])
            let d = unsafe Word(bytes[offset + 3])
            bits = littleEndian ? bits | (b << 8) | (c << 16) | (d << 24)
                : (bits << 24) | (b << 16) | (c << 8) | d
        } else if byteCount == 2 {
            let next = unsafe Word(bytes[offset + 1])
            bits = littleEndian ? bits | next << 8 : bits << 8 | next
        }
        let value = Int64((bits >> shift) & mask)
        return signed && value >= modulus / 2 ? value - modulus : value
    }

    @unsafe
    @inline(__always)
    func write(_ value: Int64, to bytes: UnsafeMutableBufferPointer<UInt8>, offset: Int) {
        let bits = (Word(truncatingIfNeeded: value) & mask) << shift
        if byteCount == 1 {
            unsafe bytes[offset] = UInt8(truncatingIfNeeded: bits)
        } else if MemoryLayout<Word>.size == 4 {
            for index in 0..<4 {
                let shift = (littleEndian ? index : 3 - index) * 8
                unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: bits >> shift)
            }
        } else {
            let low = UInt8(truncatingIfNeeded: bits)
            let high = UInt8(truncatingIfNeeded: bits >> 8)
            unsafe bytes[offset] = littleEndian ? low : high
            unsafe bytes[offset + 1] = littleEndian ? high : low
        }
    }
}
