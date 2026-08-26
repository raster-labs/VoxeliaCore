// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

enum VoxeliaImagingPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
