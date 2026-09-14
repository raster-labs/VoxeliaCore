// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

/// Typed results converge at one execution/presentation boundary. Common
/// publication metadata never fabricates a volume scene for a scalar plane.
/// Consumers requiring workload-specific evidence must inspect the case.
public enum RenderExecutionResult: Hashable, Sendable {
  case volume(RenderResult)
  case scalarPlane(ScalarPlaneExecutionResult)

  public var requestIdentity: VoxeliaDigest {
    switch self {
    case .volume(let result): result.requestIdentity
    case .scalarPlane(let result): result.requestIdentity
    }
  }
  public var viewport: RenderViewport {
    switch self {
    case .volume(let result): result.viewport
    case .scalarPlane(let result): result.viewport
    }
  }
  public var outputProfile: RenderOutputProfile {
    switch self {
    case .volume(let result): result.outputProfile
    case .scalarPlane(let result): result.outputProfile
    }
  }
  public var output: RenderOutput {
    switch self {
    case .volume(let result): result.output
    case .scalarPlane(let result): result.output
    }
  }
  public var accountedSamples: UInt64 {
    switch self {
    case .volume(let result): result.accountedSamples
    case .scalarPlane(let result): result.accountedSamples
    }
  }
  public var contentIdentity: VoxeliaDigest {
    switch self {
    case .volume(let result): result.contentIdentity
    case .scalarPlane(let result): result.contentIdentity
    }
  }
}
