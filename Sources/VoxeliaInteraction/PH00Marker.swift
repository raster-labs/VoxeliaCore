// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

enum VoxeliaInteractionPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
