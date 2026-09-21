// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaImaging

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("This Voxelia implementation supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("This Voxelia implementation requires Apple Silicon ARM64.")
#endif

/// Explicit treatment of partial sample coverage. Missing samples always expose
/// the background. The requesting domain selects how included coverage is shown.
public enum ScalarPlaneOutputCoverage: UInt8, Hashable, Sendable {
  case includedOpaque = 0
  case weightedCoverage = 1
}

/// Rounding of normalized integer output. Binary64 output is unquantized.
public enum ScalarPlaneOutputRounding: UInt8, Hashable, Sendable {
  case nearestEven = 0
  case nearestAwayFromZero = 1
}

public enum ScalarPlaneContractError: Error, Equatable, Sendable {
  case mappingRangeMustBeNormalized
  case invalidBudget
  case workOverflow
  case pixelBudgetExceeded
  case sampleBudgetExceeded
  case workingByteBudgetExceeded
  case unsupportedReferenceOutput
  case invalidMappedIntensity
}

public enum ScalarPlaneRefusalRegistry {
  public static let all: [VoxeliaRefusalIdentity] = [
    row("001", "mappingRangeMustBeNormalized"), row("002", "invalidBudget"),
    row("003", "workOverflow"), row("004", "pixelBudgetExceeded"),
    row("005", "sampleBudgetExceeded"), row("006", "workingByteBudgetExceeded"),
    row("007", "unsupportedReferenceOutput"), row("008", "invalidMappedIntensity"),
  ]
  public static func identity(for error: ScalarPlaneContractError) -> VoxeliaRefusalIdentity {
    switch error {
    case .mappingRangeMustBeNormalized: all[0]
    case .invalidBudget: all[1]
    case .workOverflow: all[2]
    case .pixelBudgetExceeded: all[3]
    case .sampleBudgetExceeded: all[4]
    case .workingByteBudgetExceeded: all[5]
    case .unsupportedReferenceOutput: all[6]
    case .invalidMappedIntensity: all[7]
    }
  }
  private static func row(_ number: String, _ name: String) -> VoxeliaRefusalIdentity {
    .init(
      code: "VOX-PLN-\(number)", severity: .safety,
      typeName: "ScalarPlaneContractError", caseName: name)
  }
}

/// Scalar slice/reformat/projection request with intensity or RGB classification. Sampling transforms each included
/// source corner before interpolation and depth reduction. The display pipeline is
/// evaluated once on the resulting value; no modality or source-format default
/// is inferred. Color encoding describes the mapping's output, independently of
/// the requested readback encoding. Background components are straight linear RGB.
public struct ScalarPlaneRenderRequest: Sendable {
  public let rasterRequest: ScalarRasterRenderRequest
  public let sampling: ScalarGridSamplingRequest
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
    sampling: ScalarGridSamplingRequest, displayMapping: ScalarDisplayMapping,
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
    sampling: ScalarGridSamplingRequest, displayPipeline: ScalarDisplayPipeline,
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
    sampling: ScalarGridSamplingRequest, mapping: ScalarPlaneMapping,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil,
    scalarOverlays: RenderScalarPlaneOverlays? = nil, overlayOrder: RenderPlaneOverlayOrder? = nil
  ) throws {
    rasterRequest = try ScalarRasterRenderRequest(sampling: sampling.samplingRequest,
      mapping: mapping, mappingColorEncoding: mappingColorEncoding, coverage: coverage,
      background: background, outputProfile: outputProfile, outputIntent: outputIntent,
      rounding: rounding, masking: masking, scalarOverlays: scalarOverlays, overlayOrder: overlayOrder)
    self.sampling = sampling
    self.mapping = rasterRequest.mapping
    self.mappingColorEncoding = rasterRequest.mappingColorEncoding
    self.coverage = rasterRequest.coverage
    self.background = rasterRequest.background
    self.outputProfile = rasterRequest.outputProfile
    self.outputIntent = rasterRequest.outputIntent
    self.rounding = rasterRequest.rounding
    self.masking = rasterRequest.masking
    self.scalarOverlays = rasterRequest.scalarOverlays
    self.overlayOrder = rasterRequest.overlayOrder
    viewport = rasterRequest.viewport
    contentIdentity = rasterRequest.contentIdentity
  }
}

/// Limits for one explicit CPU reference evaluation. Working bytes cover the
/// simultaneous sample-result, encoded-output and optional prepared mask/scalar-overlay sampler
/// payloads, excluding already
/// owned source bytes, sampling geometry, mapping tables and allocator bookkeeping. This is not a
/// Metal resource admission or a whole-process memory envelope.
public struct ScalarPlaneReferenceBudget: Hashable, Sendable {
  public let maximumPixelCount: Int
  public let maximumSampleCount: Int
  public let maximumWorkingBytes: Int
  public init(maximumPixelCount: Int, maximumSampleCount: Int, maximumWorkingBytes: Int) throws {
    guard maximumPixelCount >= 0, maximumSampleCount >= 0, maximumWorkingBytes >= 0 else {
      throw ScalarPlaneContractError.invalidBudget
    }
    self.maximumPixelCount = maximumPixelCount
    self.maximumSampleCount = maximumSampleCount
    self.maximumWorkingBytes = maximumWorkingBytes
  }
}

public struct ScalarPlaneReferenceAdmission: Hashable, Sendable {
  public let requestIdentity: VoxeliaDigest
  public let sampleCount: Int
  public let samplePayloadBytes: Int
  public let outputBytes: Int
  public let workingPayloadBytes: Int

  /// Reference execution accepts only explicit offscreen output. Live display
  /// and combined presentation/readback cannot be redirected into this path.
  public init(request: ScalarPlaneRenderRequest, budget: ScalarPlaneReferenceBudget) throws {
    try self.init(request: request.rasterRequest, budget: budget)
  }

  public init(request: ScalarRasterRenderRequest, budget: ScalarPlaneReferenceBudget) throws {
    guard request.outputIntent == .offscreenReadback,
      request.outputProfile == .linearPremultipliedRGBA64
        || request.outputProfile == .displayPremultipliedRGBA8
        || request.outputProfile == .displayPremultipliedRGBA16
    else {
      throw ScalarPlaneContractError.unsupportedReferenceOutput
    }
    let pixels = request.viewport.pixelCount
    guard pixels <= budget.maximumPixelCount else {
      throw ScalarPlaneContractError.pixelBudgetExceeded
    }
    let (samples, workOverflow) = pixels.multipliedReportingOverflow(
      by: request.sampling.depth.sampleCount)
    let (sampleBytes, sampleOverflow) = pixels.multipliedReportingOverflow(
      by: MemoryLayout<ScalarSample?>.stride)
    let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(
      by: request.outputProfile.bytesPerPixel)
    let maskSamples = try request.masking?.maximumSampleCount(pixelCount: pixels) ?? 0
    let overlaySamples = try request.scalarOverlays?.maximumSampleCount(pixelCount: pixels) ?? 0
    let (extraSamples, extraOverflow) = maskSamples.addingReportingOverflow(overlaySamples)
    let (totalSamples, totalSampleOverflow) = samples.addingReportingOverflow(extraSamples)
    let maskBytes = try request.masking?.samplerPayloadBytes ?? 0
    let (baseWorking, baseWorkingOverflow) = sampleBytes.addingReportingOverflow(bytes)
    let overlayBytes = request.scalarOverlays?.samplerPayloadBytes ?? 0
    let (samplerBytes, samplerOverflow) = maskBytes.addingReportingOverflow(overlayBytes)
    let (working, workingOverflow) = baseWorking.addingReportingOverflow(samplerBytes)
    guard !workOverflow, !sampleOverflow, !byteOverflow, !workingOverflow,
      !totalSampleOverflow, !baseWorkingOverflow, !extraOverflow, !samplerOverflow else {
      throw ScalarPlaneContractError.workOverflow
    }
    guard totalSamples <= budget.maximumSampleCount else {
      throw ScalarPlaneContractError.sampleBudgetExceeded
    }
    guard working <= budget.maximumWorkingBytes else {
      throw ScalarPlaneContractError.workingByteBudgetExceeded
    }
    requestIdentity = request.contentIdentity
    sampleCount = totalSamples
    samplePayloadBytes = sampleBytes
    outputBytes = bytes
    workingPayloadBytes = working
  }
}

/// Metadata binds an explicit reference readback to its full sampling and
/// presentation request. This receipt never proves presentation on a surface.
public struct ScalarPlaneReferenceResult: Sendable {
  /// Readback completion can enter the common execution boundary. Its output
  /// remains offscreen-only and cannot become evidence of surface presentation.
  public let executionResult: ScalarPlaneExecutionResult
  public let requestIdentity: VoxeliaDigest
  public let readback: RenderReadback
  public let admittedSamples: Int
  public let workingPayloadBytes: Int
  package init(
    request: ScalarPlaneRenderRequest, readback: RenderReadback,
    admission: ScalarPlaneReferenceAdmission
  ) throws {
    try self.init(request: request.rasterRequest, readback: readback, admission: admission)
  }

  package init(
    request: ScalarRasterRenderRequest, readback: RenderReadback,
    admission: ScalarPlaneReferenceAdmission
  ) throws {
    executionResult = try ScalarPlaneExecutionResult(
      request: request,
      output: .offscreenReadback(readback), accountedSamples: UInt64(admission.sampleCount))
    requestIdentity = request.contentIdentity
    self.readback = readback
    admittedSamples = admission.sampleCount
    workingPayloadBytes = admission.workingPayloadBytes
  }
}
