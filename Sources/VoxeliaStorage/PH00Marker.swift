// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

enum VoxeliaStoragePH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
