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

@Suite("Large-offset scalar plane precision", .serialized)
struct MetalPlaneScalarPrecisionTests {
  @Test("Offset corner values retain steep normalized responses across slab reductions")
  func offsetInterpolation() async throws {
    let dimensions = try VolumeDimensions(x: 1024, y: 3, z: 3)
    let volume = try PH03Fixture.volume(
      dimensions: dimensions, values: (0..<dimensions.voxelCount).map { $0 % 2 == 0 ? 0 : 255 })
    let field = try ScalarImageField(sourceVolume: volume)
    let domain = try ScalarValueDomainDescriptor(
      identity: .init(opaqueIdentity: volume.sourceIdentity), unit: nil, provenance: nil)
    let values = try ScalarValuePipeline(
      inputDomain: domain, outputDomain: domain, transform: .affine(.init(scale: 1, offset: -1024)))
    let grid = try ScalarSamplingGrid(
      frame: .init(
        origin: .init(x: 529 + 1.0 / 7, y: 0.25, z: 0),
        xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0),
        zAxis: .init(x: 0, y: 0, z: 1)),
      columns: 512, rows: 2, columnSpacing: 3.0 / 7, rowSpacing: 1.0 / 3)
    for descending in [false, true] {
      let points: [ScalarTransferControlPoint] =
        descending
        ? [
          .init(scalar: 0, output: 1), .init(scalar: 0.25, output: 1),
          .init(scalar: 0.5, output: 0), .init(scalar: 1, output: 0),
        ]
        : [
          .init(scalar: 0, output: 0), .init(scalar: 0.5, output: 0),
          .init(scalar: 0.75, output: 1), .init(scalar: 1, output: 1),
        ]
      for count in [1, 3] {
        for reduction in [ScalarSampleReduction.minimum, .maximum, .mean] {
          let request = try ScalarPlaneRenderRequest(
            sampling: .init(
              field: field, grid: grid,
              depth: .init(firstOffset: 0, lastOffset: count == 1 ? 0 : 2, sampleCount: count),
              interpolation: .linear, values: .pipeline(values), reduction: reduction),
            mapping: .intensity(
              .init(
                mapping: .window(.init(centre: -896.5, width: 255, function: .linearExact)),
                outputMapping: .transferFunction(
                  .init(controlPoints: points, outputRange: .normalized)))),
            mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
            background: .init(red: 0, green: 0, blue: 0, opacity: 0),
            outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
          let gpu = try await execute(request)
          let cpu = try ReferenceScalarPlaneRenderer.render(
            request,
            budget: .init(
              maximumPixelCount: 1024, maximumSampleCount: 3072, maximumWorkingBytes: 1_000_000))
          let reference = try components(cpu.readback)
          var error = 0.0
          for pixel in 0..<1024 {
            let x = 529 + 1.0 / 7 + Double(pixel % 512) * 3 / 7
            let fraction = x - floor(x)
            let value = Int(floor(x)) % 2 == 0 ? fraction : 1 - fraction
            let encoded = min(1, max(0, descending ? 2 - 4 * value : 4 * value - 2))
            let expected =
              encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
            for channel in 0..<3 {
              error = max(error, abs(gpu[pixel * 4 + channel] - expected))
              #expect(abs(reference[pixel * 4 + channel] - expected) < 1e-10)
            }
            #expect(gpu[pixel * 4 + 3] == 1)
          }
          #expect(error <= 0.000_002, "desc \(descending), depth \(count), \(reduction): \(error)")
        }
      }
    }
  }

  @Test(
    "Extreme differences retain finite means, constants and excluded coverage",
    arguments: [WindowFunction.linear, .linearExact, .sigmoid])
  func finiteExtremesAndCoverage(function: WindowFunction) async throws {
    let volume = try PH03Fixture.volume(dimensions: (2, 1, 2), values: [0, 1, 1, 0])
    let field = try ScalarImageField(sourceVolume: volume)
    let domain = try ScalarValueDomainDescriptor(
      identity: .init(opaqueIdentity: volume.sourceIdentity), unit: nil, provenance: nil)
    for constant in [false, true] {
      for exclusion in [0, 1, 2] {
        for interpolation in [ScalarInterpolation.nearest, .linear] {
          let values = try ScalarValuePipeline(
            inputDomain: domain, outputDomain: domain,
            transform: .lookupTable(
              .init(
                inputOrigin: 0, inputStep: 1,
                values: [constant ? 3e38 : -3e38, 3e38], interpolation: .nearest)),
            storedValueExclusion: exclusion == 0
              ? .none
              : .init(inclusiveLowerBound: 0, upperBound: exclusion == 1 ? 0 : 1))
          let grid = try ScalarSamplingGrid(
            frame: .init(
              origin: .init(x: 0.5, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
              yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
            columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
          let request = try ScalarPlaneRenderRequest(
            sampling: .init(
              field: field, grid: grid,
              depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: 2),
              interpolation: interpolation, values: .pipeline(values), reduction: .mean),
            mapping: .intensity(
              .init(mapping: .window(.init(centre: 0, width: 3e38, function: function)))),
            mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
            background: .init(red: 0, green: 0, blue: 0, opacity: 0),
            outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
          let actual = try await execute(request)
          let bright = function == .sigmoid ? 1 / (1 + exp(-4.0)) : 1.0
          let expected: [Double]
          if exclusion == 2 {
            expected = [0, 0, 0, 0]
          } else if exclusion == 1 {
            expected = [bright / 2, bright / 2, bright / 2, 0.5]
          } else {
            expected = [
              constant ? bright : 0.5, constant ? bright : 0.5, constant ? bright : 0.5, 1,
            ]
          }
          #expect(
            zip(actual, expected).allSatisfy { abs($0 - $1) <= 0.000_002 },
            "constant \(constant), exclusion \(exclusion), \(interpolation): \(actual), expected \(expected)"
          )
        }
      }
    }
  }

  private func execute(_ request: ScalarPlaneRenderRequest) async throws -> [Double] {
    let identity = VoxeliaOpaqueIdentity(
      domain: try .init("voxelia.tests.plane-scalar-precision.v1"), canonicalPayload: [1])
    let ledger = BoundedResourceLedger(
      ledgerIdentity: try .init(opaqueIdentity: identity),
      budget: try .init(
        maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    let executor = try MetalVolumeExecutor()
    let result = try await executor.executeScalarPlaneFloat32(
      request: request,
      maximumSampleCount: 3072, ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity)
    )
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0 && snapshot.activeReservationCount == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    guard case .offscreenReadback(let readback) = result.result.output else {
      throw MetalContractError.resourceAllocationFailed
    }
    return try components(readback)
  }

  private func components(_ readback: RenderReadback) throws -> [Double] {
    try stride(from: 0, to: readback.storage.count, by: 8).map { offset in
      var bits: UInt64 = 0
      for byte in 0..<8 {
        bits |= UInt64(try readback.storage.byte(at: offset + byte)) << (byte * 8)
      }
      return Double(bitPattern: bits)
    }
  }
}
