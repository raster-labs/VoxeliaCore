// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("This Voxelia implementation supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("This Voxelia implementation requires Apple Silicon ARM64.")
#endif

/// Three explicit channel mappings of the same sampled scalar. Each channel
/// may have its own lookup extent, resolution, interpolation and output lookup.
/// Encoding is supplied by the containing request, not inferred from a source.
/// This is scalar-to-color classification, not multicomponent image sampling.
public struct ScalarPlaneRGBMapping: Hashable, Sendable {
  public let red: ScalarDisplayPipeline
  public let green: ScalarDisplayPipeline
  public let blue: ScalarDisplayPipeline
  public let contentIdentity: VoxeliaDigest

  public init(
    red: ScalarDisplayPipeline, green: ScalarDisplayPipeline, blue: ScalarDisplayPipeline
  ) throws {
    guard red.outputRange == .normalized, green.outputRange == .normalized,
      blue.outputRange == .normalized
    else { throw ScalarPlaneContractError.mappingRangeMustBeNormalized }
    self.red = red
    self.green = green
    self.blue = blue
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-plane-rgb.v1"))
    encoder.append(red.contentIdentity)
    encoder.append(green.contentIdentity)
    encoder.append(blue.contentIdentity)
    contentIdentity = encoder.finalize()
  }
}

/// Scalar intensity or RGB classification after sampling and depth reduction.
/// Keeping intensity as a distinct case evaluates its mapping only once.
public enum ScalarPlaneMapping: Hashable, Sendable {
  case intensity(ScalarDisplayPipeline)
  case rgb(ScalarPlaneRGBMapping)

  public var contentIdentity: VoxeliaDigest {
    switch self {
    case .intensity(let pipeline): pipeline.contentIdentity
    case .rgb(let mapping): mapping.contentIdentity
    }
  }

  public var outputRange: ScalarOutputRange {
    switch self {
    case .intensity(let pipeline): pipeline.outputRange
    case .rgb: .normalized
    }
  }

  public func apply(to input: Double) throws -> (red: Double, green: Double, blue: Double) {
    switch self {
    case .intensity(let pipeline):
      let value = try pipeline.apply(to: input)
      return (value, value, value)
    case .rgb(let mapping):
      return try (
        mapping.red.apply(to: input), mapping.green.apply(to: input), mapping.blue.apply(to: input)
      )
    }
  }
}
