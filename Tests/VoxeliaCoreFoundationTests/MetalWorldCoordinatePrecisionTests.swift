// SPDX-License-Identifier: MIT

import Testing
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("World-coordinate plane parameters")
struct MetalWorldCoordinatePrecisionTests {
  @Test("Rotated and reflected source frames retain independent known voxel addresses", arguments: [false, true])
  func sourceFrame(reflected: Bool) async throws {
    let original = try PH03Fixture.volume(dimensions: (6, 5, 3), values: Array(0..<90))
    let geometry = try VoxelCenterGeometry(dimensions: original.layout.dimensions,
      origin: .init(x: -300.125, y: 200.375, z: 10.5),
      xDirection: .init(x: 0.6, y: 0.8, z: 0), yDirection: .init(x: -0.8, y: 0.6, z: 0),
      zDirection: .init(x: 0, y: 0, z: reflected ? -1 : 1), spacing: .init(x: 0.75, y: 0.5, z: 2))
    let volume = try NativeScalarVolume(storage: original.storage, layout: original.layout,
      byteOrder: original.byteOrder, significantBits: original.significantBits,
      calibration: original.calibration, polarity: original.polarity, geometry: geometry,
      sourceIdentity: original.sourceIdentity)
    let grid = try ScalarSamplingGrid(frame: .init(
      origin: geometry.frame.origin.adding(geometry.frame.xAxis.vector.scaled(by: 0.1875))
        .adding(geometry.frame.yAxis.vector.scaled(by: 0.125)),
      xAxis: geometry.frame.xAxis, yAxis: geometry.frame.yAxis, zAxis: geometry.frame.zAxis),
      columns: 6, rows: 5, columnSpacing: 0.75, rowSpacing: 0.5)
    let sampling = try ScalarGridSamplingRequest(field: .init(sourceVolume: volume), grid: grid,
      depth: .init(firstOffset: 0, lastOffset: 4, sampleCount: 3),
      interpolation: .nearest, values: .stored, reduction: .maximum)
    let coordinates = try MetalPlaneNearestCoordinates(sampling)
    // Aligned source/grid axes can cancel algebraically; rounded world-point
    // operations still couple them. Conservative admission uses the dense map.
    #expect(coordinates.bindings.isEmpty)
    #expect(coordinates.wordCount == 90)
    let sampler = try ScalarVolumeSampler(volume: volume)
    for z in 0..<3 {
      for row in 0..<5 {
        for column in 0..<6 {
          let point = try grid.point(column: column, row: row, depthOffset: Double(z) * 2)
          #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)?.value
            == Double(column + row * 6 + z * 30))
        }
      }
    }
    let request = try ScalarPlaneRenderRequest(sampling: sampling,
      mapping: .intensity(.init(mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
      mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: volume.sourceIdentity),
      budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let executor = try MetalVolumeExecutor()
    let result = try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 90,
      ledger: ledger, reservationIdentity: .init(opaqueIdentity: volume.sourceIdentity))
    guard case .offscreenReadback(let image) = result.result.output else {
      throw MetalContractError.resourceAllocationFailed
    }
    for pixel in 0..<30 {
      for component in 0..<4 {
        var bits: UInt64 = 0
        for byte in 0..<8 {
          bits |= UInt64(try image.storage.byte(at: (pixel * 4 + component) * 8 + byte)) << (byte * 8)
        }
        let expected = component == 3 ? 1 : Double(pixel + 60) / 255
        #expect(abs(Double(bitPattern: bits) - expected) <= 0.000_002)
      }
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  @Test("Translated plane samples match an independent rational ramp", arguments: [ScalarInterpolation.nearest, .linear])
  func rationalRamp(interpolation: ScalarInterpolation) async throws {
    let executor = try MetalVolumeExecutor()
    for translation in [-300.125, 300.125, -1_099_511_627_776.125, 1_099_511_627_776.125] {
      let volume = try PH03Fixture.volume(dimensions: .init(x: 1024, y: 3, z: 3),
        values: (0..<(1024 * 9)).map { UInt8($0 % 256) },
        origin: .init(x: translation, y: 0, z: 0), spacing: .init(x: 0.75, y: 0.5, z: 2))
      let grid = try ScalarSamplingGrid(frame: .init(origin: .init(x: translation + 1.625, y: 0.5, z: 2),
        xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
        columns: 192, rows: 1, columnSpacing: 4, rowSpacing: 1)
      let request = try ScalarPlaneRenderRequest(sampling: .init(field: .init(sourceVolume: volume),
        grid: grid, depth: .init(firstOffset: -2, lastOffset: 2, sampleCount: 3),
        interpolation: interpolation, values: .stored, reduction: .mean),
        mapping: .intensity(.init(mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
        mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
        background: .init(red: 0, green: 0, blue: 0, opacity: 0),
        outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
      let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: volume.sourceIdentity),
        budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
      let result = try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 576,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: volume.sourceIdentity))
      guard case .offscreenReadback(let image) = result.result.output else {
        throw MetalContractError.resourceAllocationFailed
      }
      var errors = 0
      for column in 0..<192 {
        let numerator = 13 + 32 * column
        let lower = numerator / 6
        let nearest = (2 * numerator + 6) / 12
        let expected = interpolation == .nearest ? Double(nearest % 256) / 255
          : (Double(lower % 256) + Double((lower + 1) % 256 - lower % 256) * Double(numerator % 6) / 6) / 255
        for component in 0..<4 {
          var bits: UInt64 = 0
          for byte in 0..<8 {
            bits |= UInt64(try image.storage.byte(at: (column * 4 + component) * 8 + byte)) << (byte * 8)
          }
          errors += abs(Double(bitPattern: bits) - (component == 3 ? 1 : expected)) <= 0.000_002 ? 0 : 1
        }
      }
      #expect(errors == 0, "translation \(translation), incorrect components \(errors)")
      let snapshot = await ledger.snapshot()
      #expect(snapshot.residentBytes == 0)
      #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    }
  }
}
