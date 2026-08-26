// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaPhotorealistic supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaPhotorealistic requires Apple Silicon ARM64.")
#endif

enum VoxeliaPhotorealisticPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "deferred"
}
