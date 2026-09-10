// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

public enum VolumeAxis: String, CaseIterable, Hashable, Sendable {
    case x
    case y
    case z
    case component
}

public enum VolumeArithmeticField: String, CaseIterable, Hashable, Sendable {
    case voxelCount
    case byteCount
    case byteOffset
    case worldExtent
}

public enum ImagingContractError: Error, Equatable, Sendable {
    case invalidDimension(axis: VolumeAxis, value: Int)
    case invalidComponentCount(actual: Int)
    case arithmeticOverflow(field: VolumeArithmeticField)
    case invalidSignificantBits(bitsStored: Int, highBit: Int, allocatedBits: Int)
    case significantBitsAllocatedMismatch(expected: Int, actual: Int)
    case nonFiniteCalibration
    case zeroCalibrationSlope
    case nonFiniteCalibratedValue
    case nonPositiveSpacing(axis: VolumeAxis, value: Double)
    case geometryDimensionMismatch
    case storageByteCountMismatch(expected: Int, actual: Int)
    case indexOutOfBounds(axis: VolumeAxis, index: Int, upperBound: Int)
    case invalidReductionFactor(axis: VolumeAxis, value: Int)
    case invalidReductionTarget(value: Double)
    case unsupportedReductionLayout
    case reductionBudgetExceeded(required: Int, maximum: Int)
    case invalidExclusionPolicy
    case unsupportedExclusionLayout
    case exclusionBudgetExceeded(required: Int, maximum: Int)
    case noUnusedStoredValue
    case invalidAreaReductionAxis
    case invalidAreaReductionExtent(source: Int, requested: Int)
    case areaReductionArithmeticOverflow
    case areaReductionExclusionNotRepresentable
    case areaReductionIncludedMeanExcluded
    case sourceFieldRequired
    case invalidImageSequenceLimit
    case emptyImageSequence
    case imageSequenceFrameLimitExceeded(requested: Int, maximum: Int)
    case duplicateImageFrameIdentity
    case invalidImageFrameTime
    case nonFiniteSamplingCoordinate
    case samplingComponentInterpretationUnsupported
    case samplingTransformUnavailable
    case nonFiniteSampleValue
    case invalidSamplingGrid
    case invalidSamplingDepth
    case invalidSamplingBudget
    case samplingWorkOverflow
    case invalidCategoricalLayout
    case invalidBinaryMaskPadding
    case maskGeometryMismatch
    case categoricalSelectionLimitExceeded
    case samplingBudgetExceeded(field: ScalarSamplingBudgetField, required: Int, maximum: Int)
}
