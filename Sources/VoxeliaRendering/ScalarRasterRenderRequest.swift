// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaImaging

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("This Voxelia implementation supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("This Voxelia implementation requires Apple Silicon ARM64.")
#endif

public struct ScalarRasterRenderRequest: Sendable {
  public let sampling: ScalarSamplingRequest
  public let mapping: ScalarPlaneMapping
  public let mappingColorEncoding: RenderColorEncoding
  public let coverage: ScalarPlaneOutputCoverage
  public let background: RenderLinearRGBA
  public let outputProfile: RenderOutputProfile
  public let outputIntent: RenderOutputIntent
  public let rounding: ScalarPlaneOutputRounding
  public let masking: RenderPlaneMasking?
  public let scalarOverlays: RenderScalarPlaneOverlays?
  public let overlayOrder: RenderPlaneOverlayOrder?
  public let viewport: RenderViewport
  public let contentIdentity: VoxeliaDigest

  public init(
    sampling: ScalarSamplingRequest, displayMapping: ScalarDisplayMapping,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil,
    scalarOverlays: RenderScalarPlaneOverlays? = nil, overlayOrder: RenderPlaneOverlayOrder? = nil
  ) throws {
    try self.init(
      sampling: sampling, displayPipeline: .init(mapping: displayMapping),
      mappingColorEncoding: mappingColorEncoding, coverage: coverage, background: background,
      outputProfile: outputProfile, outputIntent: outputIntent, rounding: rounding, masking: masking,
      scalarOverlays: scalarOverlays, overlayOrder: overlayOrder)
  }

  public init(
    sampling: ScalarSamplingRequest, displayPipeline: ScalarDisplayPipeline,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil,
    scalarOverlays: RenderScalarPlaneOverlays? = nil, overlayOrder: RenderPlaneOverlayOrder? = nil
  ) throws {
    try self.init(
      sampling: sampling, mapping: .intensity(displayPipeline),
      mappingColorEncoding: mappingColorEncoding, coverage: coverage, background: background,
      outputProfile: outputProfile, outputIntent: outputIntent, rounding: rounding, masking: masking,
      scalarOverlays: scalarOverlays, overlayOrder: overlayOrder)
  }

  public init(
    sampling: ScalarSamplingRequest, mapping: ScalarPlaneMapping,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil,
    scalarOverlays: RenderScalarPlaneOverlays? = nil, overlayOrder: RenderPlaneOverlayOrder? = nil
  ) throws {
    let range = mapping.outputRange
    guard range == .normalized else { throw ScalarPlaneContractError.mappingRangeMustBeNormalized }
    self.sampling = sampling
    self.mapping = mapping
    self.mappingColorEncoding = mappingColorEncoding
    self.coverage = coverage
    self.background = background
    self.outputProfile = outputProfile
    self.outputIntent = outputIntent
    self.rounding = rounding
    self.masking = masking
    self.scalarOverlays = scalarOverlays
    if let overlayOrder {
      guard overlayOrder.maskAppearanceCount == (masking?.selection.appearances.count ?? 0),
        overlayOrder.scalarLayerCount == (scalarOverlays?.layers.count ?? 0) else {
        throw RenderingContractError.invalidVolumeMasking
      }
    }
    self.overlayOrder = overlayOrder
    try scalarOverlays?.validate(geometry: sampling.geometry)
    try masking?.validate(geometry: sampling.geometry)
    viewport = try RenderViewport(columns: sampling.geometry.columns, rows: sampling.geometry.rows)
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain({
        switch sampling.geometry {
        case .plane: "voxelia.rendering.scalar-plane-request.v2"
        case .rows: "voxelia.rendering.scalar-raster-request.v1"
        }
      }()))
    encoder.append(sampling.contentIdentity)
    encoder.append(mapping.contentIdentity)
    encoder.append(mappingColorEncoding.rawValue)
    encoder.append(coverage.rawValue)
    for component in [background.red, background.green, background.blue, background.opacity] {
      try encoder.append(component)
    }
    encoder.append(outputProfile.colorEncoding.rawValue)
    encoder.append(outputProfile.componentEncoding.rawValue)
    encoder.append(outputIntent.rawValue)
    encoder.append(rounding.rawValue)
    if let masking {
      encoder.append(UInt32(0x504D_0001))
      encoder.append(masking.contentIdentity)
    }
    if let scalarOverlays {
      encoder.append(UInt32(0x534F_0001))
      encoder.append(scalarOverlays.contentIdentity)
    }
    if let overlayOrder {
      encoder.append(UInt32(0x4F52_0001))
      encoder.append(overlayOrder.contentIdentity)
    }
    contentIdentity = encoder.finalize()
  }
}

/// Reference output contracts are shared with the existing planar facade.
public typealias ScalarRasterReferenceBudget = ScalarPlaneReferenceBudget
public typealias ScalarRasterReferenceAdmission = ScalarPlaneReferenceAdmission
public typealias ScalarRasterReferenceResult = ScalarPlaneReferenceResult
public typealias ScalarRasterExecutionResult = ScalarPlaneExecutionResult
