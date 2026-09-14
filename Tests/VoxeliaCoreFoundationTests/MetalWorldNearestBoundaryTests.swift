// SPDX-License-Identifier: MIT

import Testing
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Metal exact world-boundary selection")
struct MetalWorldNearestBoundaryTests {
  @Test("Metal agrees with rational source addresses across oblique and reflected boundaries")
  func rationalReference() async throws {
    let executor = try MetalVolumeExecutor()
    let original = try PH03Fixture.volume(dimensions: (4, 4, 4), values: Array(0..<64))
    var count = 0
    for reference in WorldBoundaryReferenceVectors.cases {
      let values = reference.bits.map(Double.init(bitPattern:))
      // Same 216-case Imaging admission scope as ExactWorldBoundaryTests.
      if abs(values[0]) > 1_000_000 { continue }
      let geometry = try VoxelCenterGeometry(dimensions: original.layout.dimensions,
        origin: .init(x: values[0], y: values[1], z: values[2]),
        xDirection: .init(x: values[3], y: values[4], z: values[5]),
        yDirection: .init(x: values[6], y: values[7], z: values[8]),
        zDirection: .init(x: values[9], y: values[10], z: values[11]),
        spacing: .init(x: values[12], y: values[13], z: values[14]))
      let volume = try NativeScalarVolume(storage: original.storage, layout: original.layout,
        byteOrder: original.byteOrder, significantBits: original.significantBits,
        calibration: original.calibration, polarity: original.polarity, geometry: geometry,
        sourceIdentity: original.sourceIdentity)
      let point = try FinitePoint3D(x: values[15], y: values[16], z: values[17])
      let expected: Double? = reference.indices.contains(-1) ? nil
        : Double(reference.indices[0] + 4 * reference.indices[1] + 16 * reference.indices[2]) / 255
      try await check(executor, volume: volume, point: point, expected: expected)
      count += 1
    }
    #expect(count == 216)
  }

  @Test("Metal retains both sides and the exact tie of the world midpoint", arguments: [0, 1, 2])
  func midpoint(axis: Int) async throws {
    let executor = try MetalVolumeExecutor()
    let volume = try PH03Fixture.volume(
      dimensions: .init(x: axis == 0 ? 2 : 1, y: axis == 1 ? 2 : 1, z: axis == 2 ? 2 : 1),
      values: [0, 255],
      origin: .init(x: axis == 0 ? -1 : 0, y: axis == 1 ? -1 : 0, z: axis == 2 ? -1 : 0),
      spacing: .init(x: axis == 0 ? 3 : 1, y: axis == 1 ? 3 : 1, z: axis == 2 ? 3 : 1))
    let midpoint = 0.5
    for coordinate in [midpoint.nextDown, midpoint, midpoint.nextUp] {
      let point = try FinitePoint3D(x: axis == 0 ? coordinate : 0,
        y: axis == 1 ? coordinate : 0, z: axis == 2 ? coordinate : 0)
      try await check(executor, volume: volume, point: point, expected: coordinate < midpoint ? 0 : 1)
    }
  }

  private func check(_ executor: MetalVolumeExecutor, volume: NativeScalarVolume,
    point: FinitePoint3D, expected: Double?) async throws {
    let grid = try ScalarSamplingGrid(frame: .init(origin: point,
      xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
      columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
    let request = try ScalarPlaneRenderRequest(sampling: .init(field: .init(sourceVolume: volume),
      grid: grid, depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
      interpolation: .nearest, values: .stored, reduction: .mean),
      mapping: .intensity(.init(mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
      mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: volume.sourceIdentity),
      budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    var previous: [UInt64]?
    for _ in 0..<2 {
      let result = try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: volume.sourceIdentity))
      guard case .offscreenReadback(let image) = result.result.output else {
        throw MetalContractError.resourceAllocationFailed
      }
      var output: [UInt64] = []
      for component in 0..<4 {
        var bits: UInt64 = 0
        for byte in 0..<8 {
          bits |= UInt64(try image.storage.byte(at: component * 8 + byte)) << (byte * 8)
        }
        output.append(bits)
        let value = component == 3 ? (expected == nil ? 0 : 1) : (expected ?? 0)
        #expect(abs(Double(bitPattern: bits) - value) <= 0.000_002)
      }
      if let previous { #expect(output == previous) }
      previous = output
      #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
      let snapshot = await ledger.snapshot()
      #expect(snapshot.residentBytes == 0)
      #expect(snapshot.activeReservationCount == 0)
      #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    }
  }
}
