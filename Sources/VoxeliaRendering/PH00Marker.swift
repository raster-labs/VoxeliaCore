// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

enum VoxeliaRenderingPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
