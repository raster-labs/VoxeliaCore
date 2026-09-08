// SPDX-License-Identifier: MIT

import Foundation
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("This Voxelia implementation supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("This Voxelia implementation requires Apple Silicon ARM64.")
#endif

/// Explicit reference execution for scalar planes. Uses the same Imaging
/// sampler and Rendering display mapping that own those algorithms; it has no
/// task scheduler, device fallback, surface, DICOM interpretation or Medical rule.
public enum ReferenceScalarPlaneRenderer {
  public static func render(
    _ request: ScalarPlaneRenderRequest,
    budget: ScalarPlaneReferenceBudget
  ) throws -> ScalarPlaneReferenceResult {
    try Task.checkCancellation()
    let admission = try ScalarPlaneReferenceAdmission(request: request, budget: budget)
    let samples = try ScalarGridSampling.execute(
      request.sampling,
      budget: ScalarGridSamplingBudget(
        maximumOutputBytes: admission.samplePayloadBytes,
        maximumSampleCount: admission.sampleCount))
    var output = [UInt8](repeating: 0, count: admission.outputBytes)
    let background = request.background
    for (index, sample) in samples.samples.enumerated() {
      try Task.checkCancellation()
      let alpha: Double
      let grey: Double
      let opaqueDisplayGrey: Double?
      if let sample {
        let mapped = try request.displayPipeline.apply(to: sample.value)
        guard mapped.isFinite, (0...1).contains(mapped) else {
          throw ScalarPlaneContractError.invalidMappedIntensity
        }
        // IEC sRGB's inverse transfer curve. The color-encoding choice
        // is explicit; a VOI/display value is not implicitly linear light.
        // Formula reference: W3C CSS Color 4, color-conversion-code.
        grey =
          request.mappingColorEncoding == .linearSRGB
          ? mapped
          : (mapped <= 0.04045 ? mapped / 12.92 : pow((mapped + 0.055) / 1.055, 2.4))
        alpha = request.coverage == .includedOpaque ? 1 : sample.coverage
        // An already encoded opaque sample needs no compositing or encoding
        // round trip. Preserve its exact classification value at integer ties.
        opaqueDisplayGrey = request.mappingColorEncoding == .iecSRGB && alpha == 1 ? mapped : nil
      } else {
        grey = 0
        alpha = 0
        opaqueDisplayGrey = nil
      }
      let backgroundWeight = background.opacity * (1 - alpha)
      let red = grey * alpha + background.red * backgroundWeight
      let green = grey * alpha + background.green * backgroundWeight
      let blue = grey * alpha + background.blue * backgroundWeight
      let opacity = alpha + backgroundWeight
      let offset = index * request.outputProfile.bytesPerPixel
      if request.outputProfile == .linearPremultipliedRGBA64 {
        write(red, into: &output, at: offset)
        write(green, into: &output, at: offset + 8)
        write(blue, into: &output, at: offset + 16)
        write(opacity, into: &output, at: offset + 24)
      } else {
        let componentBytes = request.outputProfile.componentEncoding.bytesPerComponent
        let maximum = componentBytes == 1 ? 255.0 : 65535.0
        let rule: FloatingPointRoundingRule =
          request.rounding == .nearestEven
          ? .toNearestOrEven : .toNearestOrAwayFromZero
        writeNormalized(
          opaqueDisplayGrey ?? ReferenceDisplayEncoding.sRGB(fromLinear: red),
          into: &output, at: offset, componentBytes: componentBytes, maximum: maximum, rule: rule)
        writeNormalized(
          opaqueDisplayGrey ?? ReferenceDisplayEncoding.sRGB(fromLinear: green),
          into: &output, at: offset + componentBytes, componentBytes: componentBytes,
          maximum: maximum, rule: rule)
        writeNormalized(
          opaqueDisplayGrey ?? ReferenceDisplayEncoding.sRGB(fromLinear: blue),
          into: &output, at: offset + 2 * componentBytes, componentBytes: componentBytes,
          maximum: maximum, rule: rule)
        writeNormalized(
          opacity, into: &output, at: offset + 3 * componentBytes,
          componentBytes: componentBytes, maximum: maximum, rule: rule)
      }
    }
    try Task.checkCancellation()
    let readback = try RenderReadback(
      viewport: request.viewport, profile: request.outputProfile,
      storage: ImmutableByteStorage(
        adopting: output, budget: ByteStorageBudget(maximumBytes: admission.outputBytes)))
    return ScalarPlaneReferenceResult(request: request, readback: readback, admission: admission)
  }

  private static func write(_ value: Double, into bytes: inout [UInt8], at offset: Int) {
    let word = value.bitPattern
    for byte in 0..<8 { bytes[offset + byte] = UInt8(truncatingIfNeeded: word >> (byte * 8)) }
  }

  private static func writeNormalized(
    _ value: Double, into bytes: inout [UInt8], at offset: Int,
    componentBytes: Int, maximum: Double, rule: FloatingPointRoundingRule
  ) {
    let quantized = UInt16((min(max(value, 0), 1) * maximum).rounded(rule))
    bytes[offset] = UInt8(truncatingIfNeeded: quantized)
    if componentBytes == 2 { bytes[offset + 1] = UInt8(truncatingIfNeeded: quantized >> 8) }
  }
}
