// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Compensated scalar plane coordinates")
struct MetalPlaneCoordinatePrecisionTests {
  @Test("Large-index fractions survive column, row and slab construction", arguments: [0, 1, 2])
  func affineFractions(axis: Int) async throws {
    let dimensions = try VolumeDimensions(x: 1024, y: 3, z: 3)
    let volume = try PH03Fixture.volume(
      dimensions: dimensions, values: (0..<dimensions.voxelCount).map { $0 % 2 == 0 ? 0 : 255 })
    let frame = try CartesianFrame3D(
      origin: .init(x: 529 + 1.0 / 7, y: 0.2, z: 0.2),
      xAxis: axis == 0 ? .init(x: 1, y: 0, z: 0) : .init(x: 0, y: 1, z: 0),
      yAxis: axis == 0
        ? .init(x: 0, y: 1, z: 0) : (axis == 1 ? .init(x: 1, y: 0, z: 0) : .init(x: 0, y: 0, z: 1)),
      zAxis: axis == 0
        ? .init(x: 0, y: 0, z: 1) : (axis == 1 ? .init(x: 0, y: 0, z: -1) : .init(x: 1, y: 0, z: 0))
    )
    let grid = try ScalarSamplingGrid(
      frame: frame, columns: axis == 0 ? 512 : 2, rows: axis == 1 ? 512 : 2,
      columnSpacing: axis == 0 ? 3.0 / 7 : 0.3, rowSpacing: axis == 1 ? 3.0 / 7 : 0.3)
    let depth = try ScalarSamplingDepth(
      firstOffset: axis == 2 ? -1.7 : -0.1, lastOffset: axis == 2 ? 3.1 : 0.1, sampleCount: 7)
    for reduction in [ScalarSampleReduction.minimum, .maximum, .mean] {
      let request = try request(volume, grid: grid, depth: depth, reduction: reduction)
      let pixels = try await execute(request)
      let reference = try ReferenceScalarPlaneRenderer.render(
        request,
        budget: .init(
          maximumPixelCount: 2048, maximumSampleCount: 20_000, maximumWorkingBytes: 1_000_000))
      let expected = try components(reference.readback)
      let error = zip(pixels, expected).map { abs($0 - $1) }.max() ?? .infinity
      #expect(error <= 0.000_002, "unchanged strict component tolerance; observed \(error)")
      // Alternating 0/255 centres form a triangular wave, independently of the CPU renderer.
      var analyticError = 0.0
      for row in 0..<grid.rows {
        for column in 0..<grid.columns {
          let start =
            529 + 1.0 / 7
            + (axis == 0 ? Double(column) * 3 / 7 : (axis == 1 ? Double(row) * 3 / 7 : 0))
          let values = try (0..<depth.sampleCount).map { index in
            let x = start + (axis == 2 ? try depth.offset(at: index) : 0)
            let lower = floor(x)
            let fraction = x - lower
            return Int(lower) % 2 == 0 ? fraction : 1 - fraction
          }
          let expected =
            reduction == .minimum
            ? (try #require(values.min()))
            : (reduction == .maximum
              ? (try #require(values.max())) : values.reduce(0, +) / Double(values.count))
          analyticError = max(
            analyticError, abs(pixels[(column + row * grid.columns) * 4] - expected))
        }
      }
      #expect(analyticError <= 0.000_002)
    }
  }

  @Test("Residual signs determine closed half-voxel support at a large index")
  func supportBoundary() async throws {
    let volume = try PH03Fixture.volume(
      dimensions: (1024, 1, 1), values: [UInt8](repeating: 255, count: 1024))
    for x in [1023.5 - 0.000_000_02, 1023.5, 1023.5 + 0.000_000_02, -0.5 - 0.000_000_02, -0.5] {
      let grid = try ScalarSamplingGrid(
        frame: .init(
          origin: .init(x: x, y: 0, z: 0),
          xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0),
          zAxis: .init(x: 0, y: 0, z: 1)),
        columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
      let result = try await execute(
        request(
          volume, grid: grid,
          depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .mean))
      let included = x >= -0.5 && x <= 1023.5
      #expect(result == [Double](repeating: included ? 1 : 0, count: 4))
    }
  }

  private func request(
    _ volume: NativeScalarVolume, grid: ScalarSamplingGrid,
    depth: ScalarSamplingDepth, reduction: ScalarSampleReduction
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: .init(
        field: .init(sourceVolume: volume), grid: grid, depth: depth,
        interpolation: .linear, values: .stored, reduction: reduction),
      mapping: .intensity(
        .init(
          mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
      mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
  }

  private func execute(_ request: ScalarPlaneRenderRequest) async throws -> [Double] {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let result = try await executor.executeScalarPlaneFloat32(
      request: request,
      maximumSampleCount: 20_000, ledger: ledger,
      reservationIdentity: .init(opaqueIdentity: identity()))
    guard case .offscreenReadback(let readback) = result.result.output else {
      throw MetalContractError.resourceAllocationFailed
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.activeReservationCount == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
    return try components(readback)
  }

  private func identity() throws -> VoxeliaOpaqueIdentity {
    .init(domain: try .init("voxelia.tests.scalar-plane-metal.v1"), canonicalPayload: [1])
  }
  private func ledger() throws -> BoundedResourceLedger {
    .init(
      ledgerIdentity: try .init(opaqueIdentity: identity()),
      budget: try .init(
        maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
  }
  private func components(_ readback: RenderReadback) throws -> [Double] {
    try stride(from: 0, to: readback.storage.count, by: 8).map { offset in
      var bits: UInt64 = 0
      for index in 0..<8 {
        bits |= UInt64(try readback.storage.byte(at: offset + index)) << (index * 8)
      }
      return Double(bitPattern: bits)
    }
  }
}
