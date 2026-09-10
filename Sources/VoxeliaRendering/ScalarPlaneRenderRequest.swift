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
  public let sampling: ScalarGridSamplingRequest
  public let mapping: ScalarPlaneMapping
  public let mappingColorEncoding: RenderColorEncoding
  public let coverage: ScalarPlaneOutputCoverage
  public let background: RenderLinearRGBA
  public let outputProfile: RenderOutputProfile
  public let outputIntent: RenderOutputIntent
  public let rounding: ScalarPlaneOutputRounding
  public let masking: RenderPlaneMasking?
  public let viewport: RenderViewport
  public let contentIdentity: VoxeliaDigest

  public init(
    sampling: ScalarGridSamplingRequest, displayMapping: ScalarDisplayMapping,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil
  ) throws {
    try self.init(
      sampling: sampling, displayPipeline: .init(mapping: displayMapping),
      mappingColorEncoding: mappingColorEncoding, coverage: coverage, background: background,
      outputProfile: outputProfile, outputIntent: outputIntent, rounding: rounding, masking: masking)
  }

  public init(
    sampling: ScalarGridSamplingRequest, displayPipeline: ScalarDisplayPipeline,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil
  ) throws {
    try self.init(
      sampling: sampling, mapping: .intensity(displayPipeline),
      mappingColorEncoding: mappingColorEncoding, coverage: coverage, background: background,
      outputProfile: outputProfile, outputIntent: outputIntent, rounding: rounding, masking: masking)
  }

  public init(
    sampling: ScalarGridSamplingRequest, mapping: ScalarPlaneMapping,
    mappingColorEncoding: RenderColorEncoding, coverage: ScalarPlaneOutputCoverage,
    background: RenderLinearRGBA, outputProfile: RenderOutputProfile,
    outputIntent: RenderOutputIntent,
    rounding: ScalarPlaneOutputRounding = .nearestEven, masking: RenderPlaneMasking? = nil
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
    try masking?.validate(grid: sampling.grid)
    viewport = try RenderViewport(columns: sampling.grid.columns, rows: sampling.grid.rows)
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-plane-request.v2"))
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
    contentIdentity = encoder.finalize()
  }
}

/// Limits for one explicit CPU reference evaluation. Working bytes cover the
/// simultaneous sample-result, encoded-output and optional prepared mask-sampler
/// payloads, excluding already
/// owned source bytes, mapping tables and allocator bookkeeping. This is not a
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
    let (totalSamples, totalSampleOverflow) = samples.addingReportingOverflow(maskSamples)
    let maskBytes = try request.masking?.samplerPayloadBytes ?? 0
    let (baseWorking, baseWorkingOverflow) = sampleBytes.addingReportingOverflow(bytes)
    let (working, workingOverflow) = baseWorking.addingReportingOverflow(maskBytes)
    guard !workOverflow, !sampleOverflow, !byteOverflow, !workingOverflow,
      !totalSampleOverflow, !baseWorkingOverflow else {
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
    executionResult = try ScalarPlaneExecutionResult(
      request: request,
      output: .offscreenReadback(readback), accountedSamples: UInt64(admission.sampleCount))
    requestIdentity = request.contentIdentity
    self.readback = readback
    admittedSamples = admission.sampleCount
    workingPayloadBytes = admission.workingPayloadBytes
  }
}
