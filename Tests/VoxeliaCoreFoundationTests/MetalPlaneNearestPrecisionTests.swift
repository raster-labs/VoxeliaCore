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

@Suite("Nearest plane coordinate boundaries")
struct MetalPlaneNearestPrecisionTests {
  @Test("Half-index neighbours retain their side, with exact ties choosing the larger index", arguments: [0, 1, 2])
  func nearestBoundaries(axis: Int) async throws {
    let dimensions = try VolumeDimensions(x: axis == 0 ? 1024 : 1,
      y: axis == 1 ? 1024 : 1, z: axis == 2 ? 1024 : 1)
    for excluded in [false, true] {
      let volume = try PH03Fixture.volume(dimensions: dimensions,
        values: (0..<1024).map { $0 % 2 == 0 ? 0 : 255 },
        storedValueExclusion: excluded ? .init(inclusiveLowerBound: 0, upperBound: 0) : .none)
      for tie in [0.5, 529.5, 1022.5] {
        for coordinate in [tie.nextDown, tie, tie.nextUp] {
          let grid = try grid(x: axis == 0 ? coordinate : 0,
            y: axis == 1 ? coordinate : 0, z: axis == 2 ? coordinate : 0)
          let request = try request(volume, grid: grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .mean)
          let actual = try await execute(request)
          let index = Int(tie - 0.5) + (coordinate >= tie ? 1 : 0)
          let value = index % 2 == 0 ? 0.0 : 1.0
          let expected = [value, value, value, excluded && value == 0 ? 0 : 1]
          #expect(actual == expected, "axis \(axis), tie \(tie), coordinate \(coordinate), exclusion \(excluded)")
          try compareReference(request, expected: expected)
          #expect(try await execute(request) == actual)
        }
      }
    }
  }

  @Test("Nearest support retains the closed half-voxel rim", arguments: [0, 1, 2])
  func supportBoundary(axis: Int) async throws {
    let dimensions = try VolumeDimensions(x: axis == 0 ? 1024 : 1,
      y: axis == 1 ? 1024 : 1, z: axis == 2 ? 1024 : 1)
    let volume = try PH03Fixture.volume(dimensions: dimensions,
      values: [UInt8](repeating: 255, count: 1024))
    for boundary in [-0.5, 1023.5] {
      for coordinate in [boundary.nextDown, boundary, boundary.nextUp] {
        let request = try request(volume,
          grid: grid(x: axis == 0 ? coordinate : 0, y: axis == 1 ? coordinate : 0,
            z: axis == 2 ? coordinate : 0),
          depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .mean)
        let included = coordinate >= -0.5 && coordinate <= 1023.5
        let expected = [Double](repeating: included ? 1 : 0, count: 4)
        #expect(try await execute(request) == expected)
        try compareReference(request, expected: expected)
      }
    }
  }

  @Test("Column, row and depth terms preserve nearest decisions across reductions", arguments: [0, 1, 2])
  func affineTerms(axis: Int) async throws {
    let volume = try PH03Fixture.volume(dimensions: (1024, 3, 3),
      values: (0..<(1024 * 3 * 3)).map { $0 % 2 == 0 ? 0 : 255 })
    for displacement in [-0.000_000_02, 0, 0.000_000_02] {
      let frame = try CartesianFrame3D(origin: .init(x: 529.5 + displacement, y: 0, z: 0),
        xAxis: axis == 0 ? .init(x: 1, y: 0, z: 0) : .init(x: 0, y: 1, z: 0),
        yAxis: axis == 0 ? .init(x: 0, y: 1, z: 0)
          : (axis == 1 ? .init(x: 1, y: 0, z: 0) : .init(x: 0, y: 0, z: 1)),
        zAxis: axis == 0 ? .init(x: 0, y: 0, z: 1)
          : (axis == 1 ? .init(x: 0, y: 0, z: -1) : .init(x: 1, y: 0, z: 0)))
      let grid = try ScalarSamplingGrid(frame: frame, columns: axis == 0 ? 8 : 1,
        rows: axis == 1 ? 8 : 1, columnSpacing: 0.25, rowSpacing: 0.25)
      let depth = try ScalarSamplingDepth(firstOffset: 0, lastOffset: axis == 2 ? 1 : 0,
        sampleCount: axis == 2 ? 5 : 1)
      for reduction in [ScalarSampleReduction.minimum, .maximum, .mean] {
        let request = try request(volume, grid: grid, depth: depth, reduction: reduction)
        var expected = [Double]()
        for pixel in 0..<(grid.columns * grid.rows) {
          let values = (0..<depth.sampleCount).map { sample in
            let quarter = axis == 2 ? sample : pixel
            // Exact integer arithmetic determines the reference cell and side.
            let lower = 529 + (2 + quarter) / 4
            let isTie = (2 + quarter) % 4 == 2
            let index = lower + ((2 + quarter) % 4 > 2 || (isTie && displacement >= 0) ? 1 : 0)
            return index % 2 == 0 ? 0.0 : 1.0
          }
          let value = reduction == .minimum ? (try #require(values.min()))
            : (reduction == .maximum ? (try #require(values.max()))
              : values.reduce(0, +) / Double(values.count))
          expected += [value, value, value, 1]
        }
        let actual = try await execute(request)
        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) <= 0.000_002 })
        try compareReference(request, expected: expected)
      }
    }
  }

  @Test("Translated anisotropic source geometry preserves a near-tie decision")
  func sourceGeometry() async throws {
    let volume = try PH03Fixture.volume(dimensions: .init(x: 1024, y: 1, z: 1),
      values: (0..<1024).map { $0 % 2 == 0 ? 0 : 255 },
      origin: .init(x: 128, y: -64, z: 32), spacing: .init(x: 2, y: 4, z: 8))
    for displacement in [-0.000_000_02, 0, 0.000_000_02] {
      let request = try request(volume,
        grid: grid(x: 128 + 2 * (529.5 + displacement), y: -64, z: 32),
        depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .mean)
      let value = displacement < 0 ? 1.0 : 0.0
      let expected = [value, value, value, 1]
      #expect(try await execute(request) == expected)
      try compareReference(request, expected: expected)
    }
  }

  private func grid(x: Double, y: Double, z: Double) throws -> ScalarSamplingGrid {
    try .init(frame: .init(origin: .init(x: x, y: y, z: z),
      xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
      columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
  }

  private func compareReference(_ request: ScalarPlaneRenderRequest, expected: [Double]) throws {
    let reference = try ReferenceScalarPlaneRenderer.render(request,
      budget: .init(maximumPixelCount: 2048, maximumSampleCount: 20_000, maximumWorkingBytes: 1_000_000))
    #expect(try components(reference.readback) == expected)
  }

  private func request(
    _ volume: NativeScalarVolume, grid: ScalarSamplingGrid,
    depth: ScalarSamplingDepth, reduction: ScalarSampleReduction
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: .init(
        field: .init(sourceVolume: volume), grid: grid, depth: depth,
        interpolation: .nearest, values: .stored, reduction: reduction),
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
