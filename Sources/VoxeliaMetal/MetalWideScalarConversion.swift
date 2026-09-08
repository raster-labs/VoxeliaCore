// SPDX-License-Identifier: MIT
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

/// A source representation can be wider than a particular device execution
/// representation. This check is shared by resident and nonresident admission;
/// it does not change source storage or claim exact downstream Float arithmetic.
enum MetalWideScalarConversion {
  static func requireExact(_ original: Double, converted: Float) throws {
    guard Double(converted) == original else {
      throw MetalContractError.deviceScalarConversionInexact
    }
  }
}
