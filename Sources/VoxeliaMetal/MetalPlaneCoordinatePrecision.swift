// SPDX-License-Identifier: MIT

import VoxeliaImaging
import VoxeliaSpatial

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Low coordinate parts and an explicit split depth step for the shared plane
/// kernel. Sampling and display remain Float32; this is not binary64 execution.
enum MetalPlaneCoordinatePrecision {
  static func rows(
    origin: FinitePoint3D, column: FiniteVector3D, row: FiniteVector3D,
    depth: FiniteVector3D, sampling: ScalarSamplingDepth
  ) throws -> [SIMD4<Float>] {
    let step =
      sampling.sampleCount == 1
      ? 0 : (sampling.lastOffset - sampling.firstOffset) / Double(sampling.sampleCount - 1)
    let stepHigh = try finite(step)
    return try [
      SIMD4(low(origin.x), low(origin.y), low(origin.z), 0),
      SIMD4(low(column.x), low(column.y), low(column.z), 0),
      SIMD4(low(row.x), low(row.y), low(row.z), 0),
      SIMD4(low(depth.x), low(depth.y), low(depth.z), 0),
      SIMD4(low(sampling.firstOffset), low(sampling.lastOffset), stepHigh, low(step)),
    ]
  }

  private static func low(_ value: Double) throws -> Float {
    try finite(value - Double(finite(value)))
  }

  private static func finite(_ value: Double) throws -> Float {
    let converted = Float(value)
    guard converted.isFinite else { throw MetalContractError.deviceScalarConversionNotFinite }
    return converted
  }
}
