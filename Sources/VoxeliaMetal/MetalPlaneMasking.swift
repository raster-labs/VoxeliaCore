// SPDX-License-Identifier: MIT
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

enum MetalPlaneMasking {
  static func rows(_ masking: RenderPlaneMasking?, grid: ScalarSamplingGrid) throws -> [SIMD4<Float>] {
    try rows(masking, frame: grid.frame, columns: grid.columns, rows: grid.rows,
      columnSpacing: grid.columnSpacing, rowSpacing: grid.rowSpacing)
  }

  static func rows(_ masking: RenderPlaneMasking?, frame: CartesianFrame3D, columns: Int, rows: Int,
                   columnSpacing: Double, rowSpacing: Double) throws -> [SIMD4<Float>] {
    guard let masking else { return [] }
    guard (1...8_388_608).contains(masking.depth.sampleCount) else {
      throw MetalContractError.deviceMaskingNotRepresentable
    }
    let column = try frame.xAxis.vector.scaled(by: columnSpacing)
    let line = try frame.yAxis.vector.scaled(by: rowSpacing)
    let depth = frame.zAxis.vector
    let gridRows = try [row(column.x, column.y, column.z, 0), row(line.x, line.y, line.z, 0),
      row(depth.x, depth.y, depth.z, 0), row(masking.depth.firstOffset, masking.depth.lastOffset, 0, 0)]
    let span = gridRows[3].y - gridRows[3].x
    guard span.isFinite, masking.depth.sampleCount == 1 || span > 0 else {
      throw MetalContractError.deviceMaskingNotRepresentable
    }
    for x in [0, columns - 1] {
      for y in [0, rows - 1] {
        for offset in [gridRows[3].x, gridRows[3].y] {
          let point = gridRows[0] * Float(x) + gridRows[1] * Float(y) + gridRows[2] * offset
          guard (0..<3).allSatisfy({ point[$0].isFinite }) else {
            throw MetalContractError.deviceMaskingNotRepresentable
          }
        }
      }
    }
    return try gridRows + MetalVolumeMasking.rows(masking.selection, origin: frame.origin)
  }

  private static func row(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<Float> {
    let source = [x, y, z, w]
    let result = SIMD4<Float>(Float(x), Float(y), Float(z), Float(w))
    guard (0..<4).allSatisfy({ result[$0].isFinite
      && (source[$0] == 0 || abs(result[$0]) >= Float.leastNormalMagnitude) }) else {
      throw MetalContractError.deviceMaskingNotRepresentable
    }
    return result
  }
}

extension MetalVolumeExecutor {
  func acquirePlaneMaskUse(_ masking: RenderPlaneMasking?, handle: MetalResidentMaskDataHandle?,
    residency: MetalVolumeResidency, ledger: BoundedResourceLedger) async throws -> MetalResidentMaskDataUseToken? {
    guard let masking else {
      guard handle == nil else { throw MetalContractError.residentVolumeContentMismatch }
      return nil
    }
    guard let handle else { throw MetalContractError.residentVolumeMissing }
    return try await residency.acquire(handle, expectedDataIdentity: masking.selection.data.contentIdentity,
      expectedDeviceRegistryID: deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
  }
}
