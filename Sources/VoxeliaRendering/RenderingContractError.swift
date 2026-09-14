// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

public enum RenderingContractError: Error, Equatable, Sendable {
    case invalidViewportDimensions(columns: Int, rows: Int)
    case viewportPixelCountOverflow
    case nonPositiveCameraExtent
    case nonOrthonormalCameraFrame
    case rasterCoordinateOutOfBounds
    case cameraArithmeticOverflow
    case tooFewTransferControlPoints(observed: Int)
    case nonFiniteTransferControlPoint(index: Int)
    case transferChannelOutOfRange(index: Int)
    case transferScalarsNotStrictlyIncreasing(index: Int)
    case nonFiniteClassificationScalar
    case invalidQualityCommitment
    case pixelBudgetExceeded(required: UInt64, maximum: UInt64)
    case samplesPerRayExceeded(required: UInt64, maximum: UInt64)
    case totalSampleBudgetExceeded(required: UInt64, maximum: UInt64)
    case readbackByteCountMismatch(expected: Int, actual: Int)
    case readbackProfileMismatch
    case readbackViewportMismatch
    case outputIntentMismatch
    case accountedSamplesExceeded(required: UInt64, maximum: UInt64)
    case executionTicketWorkloadMismatch
    case executionResultWorkloadMismatch
    case invalidPolicyDuration
    case invalidPolicyConfiguration
    case invalidPolicyRungOrder(index: Int)
    case policyInteractionAlreadyActive
    case policyInteractionNotActive
    case policyInteractionIdentityMismatch
    case policyCommitmentMismatch
    case policyRevisionOverflow
    case settledObservationDuringInteraction
    case invalidPresentationCapacity
    case presentationAuthorityMismatch
    case presentationSurfaceMismatch
    case presentationSessionMismatch
    case presentationPermitMismatch
    case presentationAlreadyRecorded
    case nonMonotonicPresentedInstant
    case insufficientPresentedObservations(required: Int, observed: Int)
    case mixedPresentationObservationRun
    case presentationOutputIntentMismatch
    case invalidPerformanceChronology
    case insufficientPerformanceSamples(required: Int, observed: Int)
    case mixedPerformanceRun
    case missingPresentedPerformanceSample
    case presentationTargetViewportMismatch
    case presentationTargetProfileMismatch
    case presentationTargetRequiresPresentationOnly
    case presentationAlreadyCommitted
    case presentationCommitMismatch
    case invalidHeadlightPolicy
    case invalidPresentationReconstruction
    case presentationReconstructionRequiresPresentationOnly
    case invalidPresentationRayRaster
    case invalidPresentationHistoryMotion
    case invalidVolumeMasking
    case volumeMaskBudgetExceeded
}
