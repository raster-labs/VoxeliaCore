// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

enum VoxeliaSpatialPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
