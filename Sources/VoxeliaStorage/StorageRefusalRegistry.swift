// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum StorageRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        VoxeliaRefusalIdentity(
            code: "VOX-STO-001", severity: .operational,
            typeName: "StorageContractError", caseName: "invalidBudget"),
        VoxeliaRefusalIdentity(
            code: "VOX-STO-002", severity: .operational,
            typeName: "StorageContractError", caseName: "budgetExceeded"),
        VoxeliaRefusalIdentity(
            code: "VOX-STO-003", severity: .operational,
            typeName: "StorageContractError", caseName: "indexOutOfBounds"),
    ]

    public static func identity(for error: StorageContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidBudget: all[0]
        case .budgetExceeded: all[1]
        case .indexOutOfBounds: all[2]
        }
    }
}
