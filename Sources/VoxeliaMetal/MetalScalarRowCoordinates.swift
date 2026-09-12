// SPDX-License-Identifier: MIT

import Metal
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Bounded geometry metadata, never sampled values. Per-row packets are checked
/// before admission and written directly into the final admitted vector buffer.
/// Only one small packet is materialized at a time, independent of row count.
struct MetalScalarRowCoordinates {
  let vectorCount: Int
  let stride: Int
  private let rows: ScalarSamplingRows
  private let transform: AffineTransform3D
  private let depth: ScalarSamplingDepth
  private let masking: RenderPlaneMasking?

  init(rows: ScalarSamplingRows, transform: AffineTransform3D,
       depth: ScalarSamplingDepth, masking: RenderPlaneMasking?) throws {
    self.rows = rows
    self.transform = transform
    self.depth = depth
    self.masking = masking
    stride = masking == nil ? 10 : 15
    let (count, overflow) = rows.rows.multipliedReportingOverflow(by: stride)
    guard !overflow, UInt32(exactly: count) != nil else { throw MetalContractError.resourceSizeOverflow }
    vectorCount = count
    for row in 0..<rows.rows {
      if row & 127 == 0 { try Task.checkCancellation() }
      _ = try packet(at: row)
    }
    try Task.checkCancellation()
  }

  @unsafe
  func fill(_ buffer: any MTLBuffer, startVector: Int) throws {
    let pointer = unsafe buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: buffer.length / 16)
    for row in 0..<rows.rows {
      if row & 127 == 0 { try Task.checkCancellation() }
      let values = try packet(at: row)
      for (index, value) in values.enumerated() {
        unsafe pointer[startVector + row * stride + index] = value
      }
    }
    try Task.checkCancellation()
  }

  private func packet(at index: Int) throws -> [SIMD4<Float>] {
    let frame = rows.frames[index]
    let origin = try transform.transform(frame.origin)
    let worldColumn = try frame.xAxis.vector.scaled(by: rows.columnSpacing)
    let column = try transform.transform(worldColumn)
    let line = try FiniteVector3D(x: 0, y: 0, z: 0)
    let direction = try transform.transform(frame.zAxis.vector)
    var result = try [
      vector(origin.x, origin.y, origin.z, 0), vector(column.x, column.y, column.z, 0),
      vector(0, 0, 0, 0), vector(direction.x, direction.y, direction.z, 0),
      vector(depth.firstOffset, depth.lastOffset, 1, 0),
    ]
    result += try MetalPlaneCoordinatePrecision.rows(
      origin: origin, column: column, row: line, depth: direction, sampling: depth)
    if let masking {
      let maskOrigin = masking.selection.data.geometry.frame.origin
      result += try [
        maskVector(worldColumn.x, worldColumn.y, worldColumn.z, 0), maskVector(0, 0, 0, 0),
        maskVector(frame.zAxis.x, frame.zAxis.y, frame.zAxis.z, 0),
        maskVector(masking.depth.firstOffset, masking.depth.lastOffset, 0, 0),
        maskVector(maskOrigin.x - frame.origin.x, maskOrigin.y - frame.origin.y, maskOrigin.z - frame.origin.z, 0),
      ]
      let grid = Array(result[10..<14])
      let span = grid[3].y - grid[3].x
      guard span.isFinite, masking.depth.sampleCount == 1 || span > 0 else {
        throw MetalContractError.deviceMaskingNotRepresentable
      }
      for column in [0, rows.columns - 1] {
        for offset in [grid[3].x, grid[3].y] {
          let point = grid[0] * Float(column) + grid[2] * offset
          guard (0..<3).allSatisfy({ point[$0].isFinite }) else {
            throw MetalContractError.deviceMaskingNotRepresentable
          }
        }
      }
    }
    return result
  }

  private func vector(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<Float> {
    let result = SIMD4(Float(x), Float(y), Float(z), Float(w))
    guard (0..<4).allSatisfy({ result[$0].isFinite }) else {
      throw MetalContractError.deviceScalarConversionNotFinite
    }
    return result
  }

  private func maskVector(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<Float> {
    let source = [x, y, z, w]
    let result = try vector(x, y, z, w)
    guard (0..<4).allSatisfy({ source[$0] == 0 || abs(result[$0]) >= Float.leastNormalMagnitude }) else {
      throw MetalContractError.deviceMaskingNotRepresentable
    }
    return result
  }
}
