// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCompression supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCompression requires Apple Silicon ARM64.")
#endif

enum VoxeliaCompressionPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "boundary-only"
}
