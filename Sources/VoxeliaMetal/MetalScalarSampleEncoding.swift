// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Metal-internal representation shared by the transient and resident upload
/// paths and mirrored by the governed shader. Included values are required to
/// be finite, so one exact quiet-NaN payload is unambiguous without allocating
/// a second resident mask buffer.
enum MetalScalarSampleEncoding {
    static let excludedBitPattern: UInt32 = 0x7FC0_05ED
    static let excluded = Float(bitPattern: excludedBitPattern)
}
