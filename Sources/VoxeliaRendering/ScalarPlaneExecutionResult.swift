// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaImaging

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

/// Output proof for one scalar-plane workload. A presentationCompleted marker
/// records executor completion only; the existing presentation authority and
/// actual backend observation still own admission and evidence of presentation.
public struct ScalarPlaneExecutionResult: Hashable, Sendable {
  public let requestIdentity: VoxeliaDigest
  public let sourceFieldIdentity: VoxeliaDigest
  public let samplingIdentity: VoxeliaDigest
  public let mappingIdentity: VoxeliaDigest
  public let viewport: RenderViewport
  public let outputProfile: RenderOutputProfile
  public let output: RenderOutput
  public let accountedSamples: UInt64
  public let contentIdentity: VoxeliaDigest

  public init(
    request: ScalarPlaneRenderRequest, output: RenderOutput,
    accountedSamples: UInt64
  ) throws {
    try self.init(request: request.rasterRequest, output: output, accountedSamples: accountedSamples)
  }

  public init(
    request: ScalarRasterRenderRequest, output: RenderOutput,
    accountedSamples: UInt64
  ) throws {
    let (maximum, overflow) = UInt64(request.viewport.pixelCount).multipliedReportingOverflow(
      by: UInt64(request.sampling.depth.sampleCount))
    let maskSamples = try request.masking?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0
    let overlaySamples = try request.scalarOverlays?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0
    let (extraSamples, extraOverflow) = UInt64(maskSamples).addingReportingOverflow(UInt64(overlaySamples))
    let (totalMaximum, totalOverflow) = maximum.addingReportingOverflow(extraSamples)
    guard !overflow, !totalOverflow, !extraOverflow else { throw ScalarPlaneContractError.workOverflow }
    try RenderResult.validateOutput(
      output, viewport: request.viewport, profile: request.outputProfile,
      intent: request.outputIntent, maximumSamples: totalMaximum, accountedSamples: accountedSamples)
    requestIdentity = request.contentIdentity
    sourceFieldIdentity = request.sampling.field.fieldIdentity
    samplingIdentity = request.sampling.contentIdentity
    mappingIdentity = request.mapping.contentIdentity
    viewport = request.viewport
    outputProfile = request.outputProfile
    self.output = output
    self.accountedSamples = accountedSamples
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain({
        switch request.sampling.geometry {
        case .plane: "voxelia.rendering.scalar-plane-execution-result.v1"
        case .rows: "voxelia.rendering.scalar-raster-execution-result.v1"
        }
      }()))
    encoder.append(request.contentIdentity)
    encoder.append(accountedSamples)
    RenderResult.encodeOutput(output, into: &encoder)
    contentIdentity = encoder.finalize()
  }
}
