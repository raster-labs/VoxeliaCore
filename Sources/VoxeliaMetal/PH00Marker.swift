// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

enum VoxeliaMetalPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
