// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

public enum CPUContractError: Error, Equatable, Sendable {
    case nonFiniteVoxelCoordinate
    case componentOutOfBounds(index: Int, upperBound: Int)
    case componentInterpretationUnsupported
    case worldToIndexUnavailable
    case tooFewTransferControlPoints(observed: Int)
    case nonFiniteTransferControlPoint(index: Int)
    case transferChannelOutOfRange(index: Int)
    case transferScalarsNotStrictlyIncreasing(index: Int)
    case nonFiniteClassificationScalar
    case nonPositiveMarchStep
    case invalidMaximumSampleCount(Int)
    case sampleBudgetExceeded(required: Int, maximum: Int)
    case invalidImageDimensions(columns: Int, rows: Int)
    case rayCountMismatch(expected: Int, actual: Int)
    case pixelCountMismatch(expected: Int, actual: Int)
    case invalidHeadlightPlan
}
