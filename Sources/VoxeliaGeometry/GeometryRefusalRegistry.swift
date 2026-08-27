// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaGeometry supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaGeometry requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum GeometryRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .safety, "nonPositiveRayLength"),
        row("002", .operational, "distanceOutsideRay"),
        row("003", .safety, "invertedBounds"),
        row("004", .operational, "emptyParallelRayBundle"),
        row("005", .safety, "rayDirectionMismatch"),
    ]

    public static func identity(for error: GeometryContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .nonPositiveRayLength: all[0]
        case .distanceOutsideRay: all[1]
        case .invertedBounds: all[2]
        case .emptyParallelRayBundle: all[3]
        case .rayDirectionMismatch: all[4]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-GEO-\(suffix)",
            severity: severity,
            typeName: "GeometryContractError",
            caseName: caseName
        )
    }
}
