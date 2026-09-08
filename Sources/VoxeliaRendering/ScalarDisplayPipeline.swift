// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("This Voxelia implementation supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("This Voxelia implementation requires Apple Silicon ARM64.")
#endif

/// Ordered scalar classification and optional output lookup. Intermediate
/// values stay in the first mapping's explicit output range; there is no
/// implicit normalization, integer conversion or source-format interpretation.
/// This permits exact integral table composition without a normalize/rescale
/// round trip. Each stage owns its declared polarity and interpolation rule.
public struct ScalarDisplayPipeline: Hashable, Sendable {
  public let mapping: ScalarDisplayMapping
  public let postLookup: ScalarLookupDisplayMapping?
  public let outputRange: ScalarOutputRange
  public let contentIdentity: VoxeliaDigest

  public init(
    mapping: ScalarDisplayMapping, postLookup: ScalarLookupDisplayMapping? = nil
  ) throws {
    self.mapping = mapping
    self.postLookup = postLookup
    if let postLookup {
      outputRange = postLookup.outputRange
      var encoder = CanonicalDigestEncoder(
        domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-display-pipeline.v1"))
      encoder.append(mapping.contentIdentity)
      encoder.append(postLookup.contentIdentity)
      contentIdentity = encoder.finalize()
    } else {
      switch mapping {
      case .window(let value): outputRange = value.outputRange
      case .lookupTable(let value): outputRange = value.outputRange
      case .transferFunction(let value): outputRange = value.outputRange
      }
      // A one-stage pipeline is exactly the existing mapping, including identity.
      contentIdentity = mapping.contentIdentity
    }
  }

  public func apply(to input: Double) throws -> Double {
    let mapped = try mapping.apply(to: input)
    return try postLookup?.apply(to: mapped) ?? mapped
  }
}
