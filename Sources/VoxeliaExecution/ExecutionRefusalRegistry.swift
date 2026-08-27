// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaExecution supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaExecution requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ExecutionRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .safety, "invalidGeneration"),
        row("002", .safety, "generationOverflow"),
        row("003", .operational, "sessionClosed"),
        row("004", .safety, "foreignSessionTicket"),
        row("005", .safety, "ticketWorkloadIdentityMismatch"),
        row("006", .safety, "completionPermitMismatch"),
        row("007", .safety, "outputAlreadyAuthorized"),
    ]

    public static func identity(for error: ExecutionContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidGeneration: all[0]
        case .generationOverflow: all[1]
        case .sessionClosed: all[2]
        case .foreignSessionTicket: all[3]
        case .ticketWorkloadIdentityMismatch: all[4]
        case .completionPermitMismatch: all[5]
        case .outputAlreadyAuthorized: all[6]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-EXE-\(suffix)",
            severity: severity,
            typeName: "ExecutionContractError",
            caseName: caseName
        )
    }
}
