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
public enum ReferenceScalarRasterRenderer {
  public static func render(
    _ request: ScalarRasterRenderRequest,
    budget: ScalarPlaneReferenceBudget
  ) throws -> ScalarPlaneReferenceResult {
    try Task.checkCancellation()
    let admission = try ScalarPlaneReferenceAdmission(request: request, budget: budget)
    let samples = try ScalarSampling.execute(
      request.sampling,
      budget: ScalarGridSamplingBudget(
        maximumOutputBytes: admission.samplePayloadBytes,
        maximumSampleCount: admission.sampleCount))
    let masking = try request.masking.map { try RenderPlaneMaskingSampler(masking: $0, geometry: request.sampling.geometry) }
    let overlays = try request.scalarOverlays?.layers.map { try RenderScalarOverlaySampler(overlay: $0.overlay) } ?? []
    var output = [UInt8](repeating: 0, count: admission.outputBytes)
    let background = request.background
    let intensityOnly: Bool
    switch request.mapping {
    case .intensity: intensityOnly = true
    case .rgb: intensityOnly = false
    }
    for (index, sample) in samples.samples.enumerated() {
      try Task.checkCancellation()
      var alpha: Double
      var color: (red: Double, green: Double, blue: Double)
      var opaqueDisplayRGB: (red: Double, green: Double, blue: Double)?
      if let sample {
        let mapped = try request.mapping.apply(to: sample.value)
        guard mapped.red.isFinite, mapped.green.isFinite, mapped.blue.isFinite,
          (0...1).contains(mapped.red), (0...1).contains(mapped.green),
          (0...1).contains(mapped.blue)
        else {
          throw ScalarPlaneContractError.invalidMappedIntensity
        }
        if request.mappingColorEncoding == .linearSRGB {
          color = mapped
        } else {
          let red = decodeSRGB(mapped.red)
          color =
            intensityOnly
            ? (red, red, red) : (red, decodeSRGB(mapped.green), decodeSRGB(mapped.blue))
        }
        alpha = request.coverage == .includedOpaque ? 1 : sample.coverage
        // An already encoded opaque sample needs no compositing or encoding
        // round trip. Preserve its exact classification value at integer ties.
        opaqueDisplayRGB = request.mappingColorEncoding == .iecSRGB && alpha == 1 ? mapped : nil
      } else {
        color = (0, 0, 0)
        alpha = 0
        opaqueDisplayRGB = nil
      }
      if alpha > 0, let masking {
        let column = index % request.viewport.columns, row = index / request.viewport.columns
        if try !masking.allows(column: column, row: row) {
          alpha = 0
          color = (0, 0, 0)
          opaqueDisplayRGB = nil
        } else if request.overlayOrder == nil,
          let overlay = try masking.appearance(column: column, row: row), overlay.opacity > 0 {
          let remaining = 1 - overlay.opacity
          color = (color.red * remaining + overlay.red * overlay.opacity,
            color.green * remaining + overlay.green * overlay.opacity,
            color.blue * remaining + overlay.blue * overlay.opacity)
          opaqueDisplayRGB = nil
        }
      }
      // Scalar tints follow binary tint/visibility, preserve base coverage and
      // cannot revive excluded or hidden source samples. No offscreen fallback.
      if alpha > 0, let order = request.overlayOrder {
        let column = index % request.viewport.columns, row = index / request.viewport.columns
        for entry in order.entries {
          try Task.checkCancellation()
          let appearance: RenderLinearRGBA?
          switch entry {
          case .maskAppearance(let index):
            appearance = try masking?.appearance(at: index, column: column, row: row)
          case .scalarLayer(let index):
            guard let selection = request.scalarOverlays else {
              throw RenderingContractError.invalidVolumeMasking
            }
            let point = try request.sampling.geometry.point(column: column, row: row,
              depthOffset: selection.layers[index].depthOffset)
            if case .assessed(let value) = try overlays[index].sample(atWorldPoint: point) {
              appearance = value.appearance
            } else { appearance = nil }
          }
          if let overlay = appearance, overlay.opacity > 0 {
            let remaining = 1 - overlay.opacity
            color = (color.red * remaining + overlay.red * overlay.opacity,
              color.green * remaining + overlay.green * overlay.opacity,
              color.blue * remaining + overlay.blue * overlay.opacity)
            opaqueDisplayRGB = nil
          }
        }
      }
      if alpha > 0, request.overlayOrder == nil, let selection = request.scalarOverlays {
        let column = index % request.viewport.columns, row = index / request.viewport.columns
        for layer in overlays.indices {
          let point = try request.sampling.geometry.point(column: column, row: row,
            depthOffset: selection.layers[layer].depthOffset)
          if case .assessed(let value) = try overlays[layer].sample(atWorldPoint: point), value.appearance.opacity > 0 {
            let overlay = value.appearance, remaining = 1 - overlay.opacity
            color = (color.red * remaining + overlay.red * overlay.opacity,
              color.green * remaining + overlay.green * overlay.opacity,
              color.blue * remaining + overlay.blue * overlay.opacity)
            opaqueDisplayRGB = nil
          }
        }
      }
      let backgroundWeight = background.opacity * (1 - alpha)
      let red = color.red * alpha + background.red * backgroundWeight
      let green = color.green * alpha + background.green * backgroundWeight
      let blue = color.blue * alpha + background.blue * backgroundWeight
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
          opaqueDisplayRGB?.red ?? ReferenceDisplayEncoding.sRGB(fromLinear: red),
          into: &output, at: offset, componentBytes: componentBytes, maximum: maximum, rule: rule)
        writeNormalized(
          opaqueDisplayRGB?.green ?? ReferenceDisplayEncoding.sRGB(fromLinear: green),
          into: &output, at: offset + componentBytes, componentBytes: componentBytes,
          maximum: maximum, rule: rule)
        writeNormalized(
          opaqueDisplayRGB?.blue ?? ReferenceDisplayEncoding.sRGB(fromLinear: blue),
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
    return try ScalarPlaneReferenceResult(
      request: request, readback: readback, admission: admission)
  }

  // IEC sRGB inverse transfer, W3C CSS Color 4 color-conversion-code.
  // Shared by all three channels; classification encoding is explicit.
  private static func decodeSRGB(_ value: Double) -> Double {
    value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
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

/// Source-compatible planar facade; all display and sampling execution is shared.
public enum ReferenceScalarPlaneRenderer {
  public static func render(_ request: ScalarPlaneRenderRequest,
                            budget: ScalarPlaneReferenceBudget) throws -> ScalarPlaneReferenceResult {
    try ReferenceScalarRasterRenderer.render(request.rasterRequest, budget: budget)
  }
}
