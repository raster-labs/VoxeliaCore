// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaExecution supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaExecution requires Apple Silicon ARM64.")
#endif

enum VoxeliaExecutionPH00CompileMarker {
    static let phase = "PH-00"
    static let disposition = "compile-marker-only"
}
