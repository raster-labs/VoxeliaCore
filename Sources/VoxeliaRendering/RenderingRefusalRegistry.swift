// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum RenderingRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .operational, "invalidViewportDimensions"),
        row("002", .safety, "viewportPixelCountOverflow"),
        row("003", .safety, "nonPositiveCameraExtent"),
        row("004", .safety, "nonOrthonormalCameraFrame"),
        row("005", .operational, "rasterCoordinateOutOfBounds"),
        row("006", .safety, "cameraArithmeticOverflow"),
        row("007", .safety, "tooFewTransferControlPoints"),
        row("008", .safety, "nonFiniteTransferControlPoint"),
        row("009", .safety, "transferChannelOutOfRange"),
        row("010", .safety, "transferScalarsNotStrictlyIncreasing"),
        row("011", .safety, "nonFiniteClassificationScalar"),
        row("012", .safety, "invalidQualityCommitment"),
        row("013", .operational, "pixelBudgetExceeded"),
        row("014", .operational, "samplesPerRayExceeded"),
        row("015", .operational, "totalSampleBudgetExceeded"),
        row("016", .safety, "readbackByteCountMismatch"),
        row("017", .safety, "readbackProfileMismatch"),
        row("018", .safety, "readbackViewportMismatch"),
        row("019", .safety, "outputIntentMismatch"),
        row("020", .safety, "accountedSamplesExceeded"),
        row("021", .safety, "executionTicketWorkloadMismatch"),
        row("022", .safety, "executionResultWorkloadMismatch"),
        row("023", .safety, "invalidPolicyDuration"),
        row("024", .safety, "invalidPolicyConfiguration"),
        row("025", .safety, "invalidPolicyRungOrder"),
        row("026", .operational, "policyInteractionAlreadyActive"),
        row("027", .operational, "policyInteractionNotActive"),
        row("028", .safety, "policyInteractionIdentityMismatch"),
        row("029", .safety, "policyCommitmentMismatch"),
        row("030", .safety, "policyRevisionOverflow"),
        row("031", .operational, "settledObservationDuringInteraction"),
        row("032", .safety, "invalidPresentationCapacity"),
        row("033", .safety, "presentationAuthorityMismatch"),
        row("034", .safety, "presentationSurfaceMismatch"),
        row("035", .safety, "presentationSessionMismatch"),
        row("036", .safety, "presentationPermitMismatch"),
        row("037", .safety, "presentationAlreadyRecorded"),
        row("038", .safety, "nonMonotonicPresentedInstant"),
        row("039", .operational, "insufficientPresentedObservations"),
        row("040", .safety, "mixedPresentationObservationRun"),
        row("041", .safety, "presentationOutputIntentMismatch"),
        row("042", .safety, "invalidPerformanceChronology"),
        row("043", .operational, "insufficientPerformanceSamples"),
        row("044", .safety, "mixedPerformanceRun"),
        row("045", .operational, "missingPresentedPerformanceSample"),
        row("046", .safety, "presentationTargetViewportMismatch"),
        row("047", .safety, "presentationTargetProfileMismatch"),
        row("048", .safety, "presentationTargetRequiresPresentationOnly"),
        row("049", .safety, "presentationAlreadyCommitted"),
        row("050", .safety, "presentationCommitMismatch"),
        row("051", .safety, "invalidHeadlightPolicy"),
        row("052", .safety, "invalidPresentationReconstruction"),
        row("053", .safety, "presentationReconstructionRequiresPresentationOnly"),
        row("054", .safety, "invalidPresentationRayRaster"),
        row("055", .safety, "invalidPresentationHistoryMotion"),
        row("056", .safety, "invalidVolumeMasking"),
        row("057", .operational, "volumeMaskBudgetExceeded"),
    ]

    public static func identity(for error: RenderingContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidViewportDimensions: all[0]
        case .viewportPixelCountOverflow: all[1]
        case .nonPositiveCameraExtent: all[2]
        case .nonOrthonormalCameraFrame: all[3]
        case .rasterCoordinateOutOfBounds: all[4]
        case .cameraArithmeticOverflow: all[5]
        case .tooFewTransferControlPoints: all[6]
        case .nonFiniteTransferControlPoint: all[7]
        case .transferChannelOutOfRange: all[8]
        case .transferScalarsNotStrictlyIncreasing: all[9]
        case .nonFiniteClassificationScalar: all[10]
        case .invalidQualityCommitment: all[11]
        case .pixelBudgetExceeded: all[12]
        case .samplesPerRayExceeded: all[13]
        case .totalSampleBudgetExceeded: all[14]
        case .readbackByteCountMismatch: all[15]
        case .readbackProfileMismatch: all[16]
        case .readbackViewportMismatch: all[17]
        case .outputIntentMismatch: all[18]
        case .accountedSamplesExceeded: all[19]
        case .executionTicketWorkloadMismatch: all[20]
        case .executionResultWorkloadMismatch: all[21]
        case .invalidPolicyDuration: all[22]
        case .invalidPolicyConfiguration: all[23]
        case .invalidPolicyRungOrder: all[24]
        case .policyInteractionAlreadyActive: all[25]
        case .policyInteractionNotActive: all[26]
        case .policyInteractionIdentityMismatch: all[27]
        case .policyCommitmentMismatch: all[28]
        case .policyRevisionOverflow: all[29]
        case .settledObservationDuringInteraction: all[30]
        case .invalidPresentationCapacity: all[31]
        case .presentationAuthorityMismatch: all[32]
        case .presentationSurfaceMismatch: all[33]
        case .presentationSessionMismatch: all[34]
        case .presentationPermitMismatch: all[35]
        case .presentationAlreadyRecorded: all[36]
        case .nonMonotonicPresentedInstant: all[37]
        case .insufficientPresentedObservations: all[38]
        case .mixedPresentationObservationRun: all[39]
        case .presentationOutputIntentMismatch: all[40]
        case .invalidPerformanceChronology: all[41]
        case .insufficientPerformanceSamples: all[42]
        case .mixedPerformanceRun: all[43]
        case .missingPresentedPerformanceSample: all[44]
        case .presentationTargetViewportMismatch: all[45]
        case .presentationTargetProfileMismatch: all[46]
        case .presentationTargetRequiresPresentationOnly: all[47]
        case .presentationAlreadyCommitted: all[48]
        case .presentationCommitMismatch: all[49]
        case .invalidHeadlightPolicy: all[50]
        case .invalidPresentationReconstruction: all[51]
        case .presentationReconstructionRequiresPresentationOnly: all[52]
        case .invalidPresentationRayRaster: all[53]
        case .invalidPresentationHistoryMotion: all[54]
        case .invalidVolumeMasking: all[55]
        case .volumeMaskBudgetExceeded: all[56]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-REN-\(suffix)",
            severity: severity,
            typeName: "RenderingContractError",
            caseName: caseName
        )
    }
}
