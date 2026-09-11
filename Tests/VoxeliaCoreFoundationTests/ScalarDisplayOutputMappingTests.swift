// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage

@Suite("Ordered scalar output response", .serialized)
struct ScalarDisplayOutputMappingTests {
  @Test("Final response preserves non-normalized classification and intermediate output lookup")
  func stageOrdering() throws {
    let pipeline = try pipeline()
    let expected = [0.6, 0.18, 0.8, 0.54, 0.74]
    for (index, value) in expected.enumerated() {
      #expect(abs(try pipeline.apply(to: Double(index)) - value) < 1e-12)
    }
    #expect(pipeline.outputRange == .normalized)
    #expect(throws: ScalarPresentationContractError.nonFiniteMappingInput) {
      try pipeline.apply(to: .nan)
    }
    let preceding = try ScalarDisplayPipeline(
      mapping: pipeline.mapping, postLookup: pipeline.postLookup)
    #expect(preceding.contentIdentity != pipeline.contentIdentity)
    let other = try ScalarDisplayPipeline(
      mapping: pipeline.mapping, postLookup: pipeline.postLookup,
      outputMapping: .window(.init(centre: 0.5, width: 1, function: .linearExact)))
    #expect(other.contentIdentity != pipeline.contentIdentity)
    let bare = try ScalarDisplayPipeline(mapping: pipeline.mapping)
    #expect(bare.contentIdentity == pipeline.mapping.contentIdentity)
  }

  @Test(
    "Mixed two/three-stage RGB channels preserve masks, precision rows, coverage and resource drain",
    arguments: [ScalarInterpolation.nearest, .linear])
  func sharedMetal(interpolation: ScalarInterpolation) async throws {
    let volume = try PH03Fixture.volume(dimensions: (5, 1, 1), values: [0, 1, 2, 3, 4])
    let red = try pipeline()
    let green = try ScalarDisplayPipeline(mapping: red.mapping, postLookup: red.postLookup)
    let blue = try ScalarDisplayPipeline(
      mapping: .window(.init(centre: 2, width: 4, function: .linearExact)))
    let mapping = try ScalarPlaneMapping.rgb(.init(red: red, green: green, blue: blue))
    let fixture = PlaneMaskReferenceTests()
    let depth = try fixture.depth(0)
    let selected = try fixture.selection(volume, bits: [0b10101], visible: 0)
    let visibility = try RenderVolumeMasking(
      data: selected.data, visibilityMaskIndex: 0,
      visibleOutsideMask: false, appearances: [], maximumAppearanceCount: 0)
    for masked in [false, true] {
      let masking: RenderPlaneMasking? =
        try masked
        ? .init(selection: visibility, depth: depth, reduction: .any)
        : nil
      let base = try fixture.request(
        volume, columns: 7, origin: .init(x: -1, y: 0, z: 0), interpolation: interpolation)
      let request = try ScalarPlaneRenderRequest(
        sampling: base.sampling, mapping: mapping,
        mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage, background: base.background,
        outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback,
        masking: masking)
      let reference = try fixture.render(request)
      let executor = try MetalVolumeExecutor()
      let identity = VoxeliaOpaqueIdentity(
        domain: try .init("voxelia.tests.output-response.v1"), canonicalPayload: [1])
      let ledger = BoundedResourceLedger(
        ledgerIdentity: try .init(opaqueIdentity: identity),
        budget: try .init(
          maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
      let result = try await executor.executeScalarPlaneFloat32(
        request: request, maximumSampleCount: 32,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity))
      guard case .offscreenReadback(let readback) = result.result.output else {
        Issue.record("Explicit readback required")
        return
      }
      let actual = try components(readback)
      let cpu = try components(reference.readback)
      try #require(actual.count == 28 && cpu.count == 28)
      #expect(zip(actual, cpu).allSatisfy { abs($0 - $1) <= 0.000_002 })
      let redValues = [0.6, 0.18, 0.8, 0.54, 0.74]
      let greenValues = [0.2, 0.9, 0.1, 0.7, 0.4]
      for pixel in 0..<7 {
        let included = (1...5).contains(pixel) && (!masked || pixel % 2 == 1)
        let expected: [Double] =
          included
          ? [redValues[pixel - 1], greenValues[pixel - 1], Double(pixel - 1) / 4, 1] : [0, 0, 0, 0]
        for channel in 0..<4 {
          #expect(abs(actual[pixel * 4 + channel] - expected[channel]) <= 0.000_002)
        }
      }
      #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
      let snapshot = await ledger.snapshot()
      #expect(snapshot.residentBytes == 0 && snapshot.activeReservationCount == 0)
      #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    }
  }

  private func pipeline() throws -> ScalarDisplayPipeline {
    try .init(
      mapping: .window(
        .init(
          centre: 2, width: 4, function: .linearExact,
          outputRange: .init(lowerBound: 0, upperBound: 4))),
      postLookup: .init(
        table: .init(
          inputOrigin: 0, inputStep: 1,
          values: [0.2, 0.9, 0.1, 0.7, 0.4], interpolation: .linear), outputRange: .normalized),
      outputMapping: .transferFunction(
        .init(
          controlPoints: [
            .init(scalar: 0, output: 1), .init(scalar: 0.25, output: 0.5),
            .init(scalar: 0.5, output: 0.9), .init(scalar: 1, output: 0),
          ], outputRange: .normalized)))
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
