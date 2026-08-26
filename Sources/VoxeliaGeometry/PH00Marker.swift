// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaGeometry supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaGeometry requires Apple Silicon ARM64.")
#endif

enum VoxeliaGeometryPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
