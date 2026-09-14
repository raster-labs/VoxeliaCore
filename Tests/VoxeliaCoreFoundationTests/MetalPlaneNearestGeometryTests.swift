// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Shared nearest plane geometry")
struct MetalPlaneNearestGeometryTests {
  @Test("Translated non-binary spacing uses the same world query on CPU and Metal", arguments: [false, true])
  func transformedReference(rowMajor: Bool) async throws {
    let volume = try PH03Fixture.volume(dimensions: .init(x: 1024, y: 3, z: 3),
      values: (0..<(1024 * 9)).map { $0 % 2 == 0 ? 0 : 255 },
      origin: .init(x: -300.125, y: 200.375, z: 10.5), spacing: .init(x: 0.75, y: 0.5, z: 2))
    let frame = try CartesianFrame3D(origin: .init(x: -298.5, y: 200.875, z: 12.5),
      xAxis: rowMajor ? .init(x: 0, y: 1, z: 0) : .init(x: 1, y: 0, z: 0),
      yAxis: rowMajor ? .init(x: 1, y: 0, z: 0) : .init(x: 0, y: 1, z: 0),
      zAxis: .init(x: 0, y: 0, z: rowMajor ? -1 : 1))
    let grid = try ScalarSamplingGrid(frame: frame, columns: rowMajor ? 1 : 192,
      rows: rowMajor ? 192 : 1, columnSpacing: 4, rowSpacing: 4)
    for reduction in [ScalarSampleReduction.minimum, .maximum, .mean] {
      let request = try request(volume, grid: grid,
        depth: .init(firstOffset: -2, lastOffset: 2, sampleCount: 3), reduction: reduction)
      try await compare(request)
    }
  }

  @Test("Coupled oblique coordinates include exclusions and outside support")
  func coupledReference() async throws {
    let volume = try PH03Fixture.volume(dimensions: (16, 16, 3),
      values: (0..<(16 * 16 * 3)).map { UInt8(($0 * 37) % 256) },
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 31))
    let grid = try ScalarSamplingGrid(frame: .init(origin: .init(x: 5.5, y: -2.5, z: 1),
      xAxis: .init(x: 0.6, y: 0.8, z: 0), yAxis: .init(x: -0.8, y: 0.6, z: 0),
      zAxis: .init(x: 0, y: 0, z: 1)), columns: 20, rows: 20, columnSpacing: 0.75, rowSpacing: 0.75)
    for reduction in [ScalarSampleReduction.minimum, .maximum, .mean] {
      try await compare(request(volume, grid: grid,
        depth: .init(firstOffset: -1.5, lastOffset: 1.5, sampleCount: 7), reduction: reduction))
    }
  }

  private func compare(_ request: ScalarPlaneRenderRequest) async throws {
    let reference = try ReferenceScalarPlaneRenderer.render(request,
      budget: .init(maximumPixelCount: 2048, maximumSampleCount: 20_000, maximumWorkingBytes: 1_000_000))
    let expected = try components(reference.readback)
    let actual = try await execute(request)
    #expect(actual.count == expected.count)
    #expect(zip(actual, expected).allSatisfy { abs($0 - $1) <= 0.000_002 })
    #expect(try await execute(request) == actual)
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

extension MetalPlaneNearestGeometryTests {
  @Test("Shared nearest geometry retains independent axis support and increasing ties")
  func independentAxes() throws {
    let volume = try PH03Fixture.volume(dimensions: (4, 2, 1), values: Array(0..<8))
    let sampler = try ScalarVolumeSampler(volume: volume)
    for boundary in [-0.5, 0.5, 2.5, 3.5] {
      for coordinate in [boundary.nextDown, boundary, boundary.nextUp] {
        let indices = try sampler.nearestVoxelIndices(at: .init(x: coordinate, y: 2, z: 0))
        let expected: Int?
        if coordinate < -0.5 || coordinate > 3.5 { expected = nil }
        else if coordinate < 0.5 { expected = 0 }
        else if coordinate < 1.5 { expected = 1 }
        else if coordinate < 2.5 { expected = 2 }
        else { expected = 3 }
        #expect(indices.x == expected)
        #expect(indices.y == nil)
        #expect(indices.z == 0)
      }
    }
  }

  @Test("Compact and dense geometry payloads are bounded and charged before admission", arguments: [false, true])
  func geometryAdmission(coupled: Bool) async throws {
    let volume = try PH03Fixture.volume(dimensions: (16, 16, 3), values: [UInt8](repeating: 255, count: 768))
    let grid = try ScalarSamplingGrid(frame: .init(origin: .init(x: 0, y: 0, z: 1),
      xAxis: coupled ? .init(x: 0.6, y: 0.8, z: 0) : .init(x: 1, y: 0, z: 0),
      yAxis: coupled ? .init(x: -0.8, y: 0.6, z: 0) : .init(x: 0, y: 1, z: 0),
      zAxis: .init(x: 0, y: 0, z: 1)), columns: 20, rows: 20, columnSpacing: 0.75, rowSpacing: 0.75)
    let request = try request(volume, grid: grid,
      depth: .init(firstOffset: -1, lastOffset: 1, sampleCount: 7), reduction: .mean)
    let plan = try MetalScalarPlanePlan(request: request, maximumSampleCount: 2800)
    let coordinates = try #require(plan.nearestCoordinates)
    #expect(coordinates.wordCount == (coupled ? 2800 : 47))
    #expect(coordinates.bindings == (coupled ? [] : [1, 2, 3]))
    #expect(plan.lengths.count == 5)
    #expect(plan.lengths[3] == (coupled ? 11216 : 208))
    #expect(plan.nearestStartWord == 4)
    let executor = try MetalVolumeExecutor()
    let ample = try ledger()
    let required = try await executor.modeledScalarPlaneBytes(plan, includingSource: true, ledger: ample)
    let tight = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: identity()),
      budget: .init(maximumResidentBytes: required - 1, allocationGranularityBytes: 16 * 1024))
    await #expect(throws: (any Error).self) {
      try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 2800,
        ledger: tight, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    let refused = await tight.snapshot()
    #expect(refused.lifetimeReservationCount == 0)
    #expect(refused.residentBytes == 0)
    let exact = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: identity()),
      budget: .init(maximumResidentBytes: required, allocationGranularityBytes: 16 * 1024))
    let result = try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 2800,
      ledger: exact, reservationIdentity: .init(opaqueIdentity: identity()))
    #expect(result.accountedResourceBytes == required)
    #expect(result.actualAllocatedBytes <= required)
    let drained = await exact.snapshot()
    #expect(drained.residentBytes == 0)
    #expect(drained.cumulativeReservedBytes == drained.cumulativeReleasedBytes)
    let cancelled = Task {
      unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
      await #expect(throws: CancellationError.self) {
        try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 2800,
          ledger: ample, reservationIdentity: .init(opaqueIdentity: identity()))
      }
    }
    await cancelled.value
    #expect(await ample.snapshot().lifetimeReservationCount == 0)
  }
}
