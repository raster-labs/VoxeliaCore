// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum InteractionRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .safety, "invalidEpoch"),
        row("002", .safety, "epochOverflow"),
        row("003", .safety, "invalidRevision"),
        row("004", .safety, "revisionOverflow"),
        row("005", .operational, "gestureAlreadyActive"),
        row("006", .operational, "gestureNotActive"),
        row("007", .safety, "sessionIdentityMismatch"),
        row("008", .safety, "gestureIdentityMismatch"),
        row("009", .safety, "epochMismatch"),
        row("010", .operational, "staleRevision"),
        row("011", .safety, "revisionMismatch"),
        row("012", .safety, "intentMismatch"),
        row("013", .operational, "sessionClosed"),
    ]

    public static func identity(
        for error: InteractionContractError
    ) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidEpoch: all[0]
        case .epochOverflow: all[1]
        case .invalidRevision: all[2]
        case .revisionOverflow: all[3]
        case .gestureAlreadyActive: all[4]
        case .gestureNotActive: all[5]
        case .sessionIdentityMismatch: all[6]
        case .gestureIdentityMismatch: all[7]
        case .epochMismatch: all[8]
        case .staleRevision: all[9]
        case .revisionMismatch: all[10]
        case .intentMismatch: all[11]
        case .sessionClosed: all[12]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-INT-\(suffix)",
            severity: severity,
            typeName: "InteractionContractError",
            caseName: caseName
        )
    }
}
