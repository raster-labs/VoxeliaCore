// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum CPURefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .safety, "nonFiniteVoxelCoordinate"),
        row("002", .operational, "componentOutOfBounds"),
        row("003", .safety, "componentInterpretationUnsupported"),
        row("004", .safety, "worldToIndexUnavailable"),
        row("005", .safety, "tooFewTransferControlPoints"),
        row("006", .safety, "nonFiniteTransferControlPoint"),
        row("007", .safety, "transferChannelOutOfRange"),
        row("008", .safety, "transferScalarsNotStrictlyIncreasing"),
        row("009", .safety, "nonFiniteClassificationScalar"),
        row("010", .safety, "nonPositiveMarchStep"),
        row("011", .operational, "invalidMaximumSampleCount"),
        row("012", .operational, "sampleBudgetExceeded"),
        row("013", .operational, "invalidImageDimensions"),
        row("014", .operational, "rayCountMismatch"),
        row("015", .safety, "pixelCountMismatch"),
        row("016", .safety, "invalidHeadlightPlan"),
    ]

    public static func identity(for error: CPUContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .nonFiniteVoxelCoordinate: all[0]
        case .componentOutOfBounds: all[1]
        case .componentInterpretationUnsupported: all[2]
        case .worldToIndexUnavailable: all[3]
        case .tooFewTransferControlPoints: all[4]
        case .nonFiniteTransferControlPoint: all[5]
        case .transferChannelOutOfRange: all[6]
        case .transferScalarsNotStrictlyIncreasing: all[7]
        case .nonFiniteClassificationScalar: all[8]
        case .nonPositiveMarchStep: all[9]
        case .invalidMaximumSampleCount: all[10]
        case .sampleBudgetExceeded: all[11]
        case .invalidImageDimensions: all[12]
        case .rayCountMismatch: all[13]
        case .pixelCountMismatch: all[14]
        case .invalidHeadlightPlan: all[15]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-CPU-\(suffix)",
            severity: severity,
            typeName: "CPUContractError",
            caseName: caseName
        )
    }
}
