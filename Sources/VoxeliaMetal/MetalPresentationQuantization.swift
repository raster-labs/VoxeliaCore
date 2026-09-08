// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Display-only rounding for the executor's fixed sRGB8 target. Scalar
/// integration, float readback and retained presentation history stay linear.
enum MetalPresentationQuantization {
  static func fragment(in library: any MTLLibrary) throws -> any MTLFunction {
    guard let function = library.makeFunction(name: MetalShaderAuthority.displayFragmentEntryPoint) else {
      throw MetalContractError.shaderEntryPointMissing
    }
    return function
  }
}
