// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaStorage

/// Non-reserving, point-in-time transient-frame admission for an already
/// resident volume. Existing ledger occupancy is included in the admission;
/// the result is not a resource lease or a promise about later submission.
public struct MetalResidentPresentationPreflight: Hashable, Sendable {
  public let requestIdentity: VoxeliaDigest
  public let transientFrame: ResourceFootprint

  init(requestIdentity: VoxeliaDigest, transientFrame: ResourceFootprint) {
    self.requestIdentity = requestIdentity
    self.transientFrame = transientFrame
  }
}
