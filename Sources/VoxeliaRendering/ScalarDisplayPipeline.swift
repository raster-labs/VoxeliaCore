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
  /// Optional final response, evaluated after classification and output lookup.
  /// Its input is the preceding stage's declared output, without quantization.
  public let outputMapping: ScalarDisplayMapping?
  public let outputRange: ScalarOutputRange
  public let contentIdentity: VoxeliaDigest

  public init(
    mapping: ScalarDisplayMapping, postLookup: ScalarLookupDisplayMapping? = nil,
    outputMapping: ScalarDisplayMapping? = nil
  ) throws {
    self.mapping = mapping
    self.postLookup = postLookup
    self.outputMapping = outputMapping
    let precedingRange: ScalarOutputRange
    let precedingIdentity: VoxeliaDigest
    if let postLookup {
      precedingRange = postLookup.outputRange
      var encoder = CanonicalDigestEncoder(
        domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-display-pipeline.v1"))
      encoder.append(mapping.contentIdentity)
      encoder.append(postLookup.contentIdentity)
      precedingIdentity = encoder.finalize()
    } else {
      switch mapping {
      case .window(let value): precedingRange = value.outputRange
      case .lookupTable(let value): precedingRange = value.outputRange
      case .transferFunction(let value): precedingRange = value.outputRange
      }
      // A one-stage pipeline is exactly the existing mapping, including identity.
      precedingIdentity = mapping.contentIdentity
    }
    if let outputMapping {
      switch outputMapping {
      case .window(let value): outputRange = value.outputRange
      case .lookupTable(let value): outputRange = value.outputRange
      case .transferFunction(let value): outputRange = value.outputRange
      }
      var encoder = CanonicalDigestEncoder(
        domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-display-pipeline.v2"))
      encoder.append(precedingIdentity)
      encoder.append(outputMapping.contentIdentity)
      contentIdentity = encoder.finalize()
    } else {
      outputRange = precedingRange
      contentIdentity = precedingIdentity
    }
  }

  public func apply(to input: Double) throws -> Double {
    let mapped = try mapping.apply(to: input)
    let output = try postLookup?.apply(to: mapped) ?? mapped
    return try outputMapping?.apply(to: output) ?? output
  }
}
