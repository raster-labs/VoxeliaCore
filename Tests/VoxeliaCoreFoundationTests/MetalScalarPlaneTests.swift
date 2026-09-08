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

@Suite("Scalar plane compute in the shared Metal executor")
struct MetalScalarPlaneTests {
  @Test("single-axis support, nearest ties, half-voxel rims and anisotropic geometry")
  func geometryAndSingleAxes() async throws {
    let executor = try MetalVolumeExecutor()
    for dimensions in [(1, 1, 1), (1, 3, 2), (3, 1, 2), (3, 2, 1), (3, 3, 3)] {
      let count = dimensions.0 * dimensions.1 * dimensions.2
      let volume = try PH03Fixture.volume(
        dimensions: .init(x: dimensions.0, y: dimensions.1, z: dimensions.2),
        values: (0..<count).map { UInt8(($0 * 17) % 255) },
        origin: .init(x: 100, y: -200, z: 30), spacing: .init(x: 2, y: 3, z: 4))
      for interpolation in [ScalarInterpolation.nearest, .linear] {
        let request = try request(
          volume, origin: (98.5, -201.5, 30), spacing: 0.5,
          columns: 19, rows: 17, interpolation: interpolation)
        _ = try await compare(executor, request)
      }
    }
  }

  @Test("nonlinear values precede interpolation; exclusions renormalize support")
  func nonlinearCornerPipeline() async throws {
    let executor = try MetalVolumeExecutor()
    let volume = try PH03Fixture.volume(dimensions: (2, 2, 1), values: [0, 1, 2, 3])
    let domain = try ScalarValueDomainDescriptor(
      identity: .init(opaqueIdentity: identity()), unit: nil, provenance: nil)
    for exclusion in [
      ScalarStoredValueExclusion.none, try .init(inclusiveLowerBound: 0, upperBound: 0),
    ] {
      let pipeline = try ScalarValuePipeline(
        inputDomain: domain, outputDomain: domain,
        transform: .lookupTable(
          .init(inputOrigin: 0, inputStep: 1, values: [0, 100, 400, 900], interpolation: .linear)),
        storedValueExclusion: exclusion)
      let result = try await compare(
        executor,
        request(
          volume, origin: (0.5, 0.5, 0),
          values: .pipeline(pipeline),
          mapping: .intensity(
            .init(mapping: .window(.init(centre: 450, width: 900, function: .linearExact))))))
      let coverage = exclusion == .none ? 1.0 : 0.75
      // Included scalar sum is 1400 in both cases: 350 or 1400/3 before mapping.
      #expect(abs(result[0] - 350.0 / 900.0) < 0.000_001)
      #expect(abs(result[3] - coverage) < 0.000_001)
    }
  }

  @Test("negative calibration and maximum/minimum/coverage-weighted mean before display")
  func slabReduction() async throws {
    let executor = try MetalVolumeExecutor()
    let base = try PH03Fixture.volume(
      dimensions: (2, 2, 3),
      values: [0, 0, 0, 0, 10, 20, 30, 40, 50, 60, 70, 80],
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
    let volume = try NativeScalarVolume(
      storage: base.storage, layout: base.layout,
      byteOrder: base.byteOrder, significantBits: base.significantBits,
      calibration: .init(slope: -2, intercept: 200), polarity: .lowValuesBright,
      geometry: base.geometry, sourceIdentity: base.sourceIdentity,
      storedValueExclusion: base.storedValueExclusion)
    for reduction in [ScalarSampleReduction.maximum, .minimum, .mean] {
      let result = try await compare(
        executor,
        request(
          volume, origin: (0.5, 0.5, 0),
          depth: .init(firstOffset: -1, lastOffset: 3, sampleCount: 5),
          values: .calibrated, reduction: reduction))
      let scalar = reduction == .maximum ? 150.0 : (reduction == .minimum ? 70.0 : 110.0)
      #expect(abs(result[0] - scalar / 255 * 0.4) < 0.000_001)
      #expect(abs(result[3] - 0.4) < 0.000_001)
    }
  }

  @Test("all window functions, LUT interpolation, post stages and independent RGB channels")
  func mappingStages() async throws {
    let executor = try MetalVolumeExecutor()
    let volume = try PH03Fixture.volume(
      dimensions: (9, 1, 1), values: [0, 31, 63, 95, 127, 159, 191, 223, 255])
    var mappings = [ScalarDisplayPipeline]()
    for function in [WindowFunction.linear, .linearExact, .sigmoid] {
      for polarity in [PresentationPolarity.lowValuesDark, .lowValuesBright] {
        mappings.append(
          try .init(
            mapping: .window(.init(centre: 127, width: 140, function: function, polarity: polarity))
          ))
      }
    }
    mappings.append(try .init(mapping: .window(.init(centre: 127.5, width: 1, function: .linear))))
    for interpolation in [ScalarLookupInterpolation.nearest, .linear] {
      let base = try ScalarLookupDisplayMapping(
        table: .init(
          inputOrigin: 31, inputStep: 32,
          values: [0, 0.8, 0.1, 1, 0.6], interpolation: interpolation), outputRange: .normalized,
        polarity: .lowValuesBright)
      mappings.append(try .init(mapping: .lookupTable(base)))
      mappings.append(
        try .init(
          mapping: .lookupTable(base),
          postLookup: .init(
            table: .init(
              inputOrigin: 0, inputStep: 0.25, values: [0.5, 0, 1, 0.25, 0.75],
              interpolation: interpolation),
            outputRange: .normalized)))
    }
    mappings.append(
      try .init(
        mapping: .transferFunction(
          .init(
            controlPoints: [
              .init(scalar: 0, output: 1), .init(scalar: 63, output: 0.2),
              .init(scalar: 159, output: 0.7), .init(scalar: 255, output: 0),
            ], outputRange: .normalized, polarity: .lowValuesBright))))
    for mapping in mappings {
      _ = try await compare(executor, request(volume, columns: 9, mapping: .intensity(mapping)))
    }
    _ = try await compare(
      executor,
      request(
        volume, columns: 9,
        mapping: .rgb(
          .init(
            red: mappings[0], green: mappings[8], blue: mappings[11]))))
  }

  @Test("encoded scalar color is decoded before linear-light partial-coverage composition")
  func colorAndBackground() async throws {
    let executor = try MetalVolumeExecutor()
    let volume = try PH03Fixture.volume(
      dimensions: (2, 1, 1), values: [0, 128],
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
    for coverage in [ScalarPlaneOutputCoverage.weightedCoverage, .includedOpaque] {
      _ = try await compare(
        executor,
        request(
          volume, origin: (-0.75, 0, 0), spacing: 0.25,
          columns: 11, encoding: .iecSRGB, coverage: coverage,
          background: .init(red: 0.8, green: 0.4, blue: 0.2, opacity: 0.5)))
    }
  }

  @Test("oblique reconstruction and all reductions compare with the independent CPU backend")
  func obliqueCoverage() async throws {
    let executor = try MetalVolumeExecutor()
    let volume = try PH03Fixture.volume(
      dimensions: (5, 5, 5),
      values: (0..<125).map { UInt8(($0 * 71 + 19) % 256) },
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 20))
    for angle in [0.17, 0.73, 1.21] {
      for reduction in [ScalarSampleReduction.maximum, .minimum, .mean] {
        let sampling = try ScalarGridSamplingRequest(
          field: .init(sourceVolume: volume),
          grid: .init(
            frame: .init(
              origin: .init(x: 2, y: 2, z: 2),
              xAxis: .init(x: cos(angle), y: 0, z: -sin(angle)), yAxis: .init(x: 0, y: 1, z: 0),
              zAxis: .init(x: sin(angle), y: 0, z: cos(angle))), columns: 13, rows: 13,
            columnSpacing: 0.25, rowSpacing: 0.25),
          depth: .init(firstOffset: -3, lastOffset: 3, sampleCount: 17), interpolation: .linear,
          values: .stored, reduction: reduction)
        let request = try ScalarPlaneRenderRequest(
          sampling: sampling,
          displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
          mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
          background: .init(red: 0, green: 0, blue: 0, opacity: 0),
          outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
        _ = try await compare(executor, request)
      }
    }
  }

  @Test(
    "work and output admission precede reservations; device conversion refusal releases its reservation"
  )
  func admissionAndUnwind() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let normal = try request(source)
    await #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
      try await executor.executeScalarPlaneFloat32(
        request: normal, maximumSampleCount: 0,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    for intent in [RenderOutputIntent.presentationOnly, .presentationAndReadback] {
      await #expect(throws: MetalContractError.unsupportedOutputIntent) {
        try await executor.executeScalarPlaneFloat32(
          request: request(source, intent: intent), maximumSampleCount: 1,
          ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
      }
    }
    await #expect(throws: MetalContractError.unsupportedOutputProfile) {
      try await executor.executeScalarPlaneFloat32(
        request: request(source, profile: .displayPremultipliedRGBA8), maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    let invalid = try ScalarDisplayPipeline(
      mapping: .transferFunction(
        .init(
          controlPoints: [
            .init(scalar: 16_777_216, output: 0), .init(scalar: 16_777_217, output: 1),
          ], outputRange: .normalized)))
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) {
      try await executor.executeScalarPlaneFloat32(
        request: request(source, mapping: .intensity(invalid)), maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.lifetimeReservationCount == 1)
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  @Test("wide source refusal and cancellation do not alter source storage or retain resources")
  func wideSourceAndCancellation() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let base = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let source = try NativeScalarVolume(
      storage: .init(copying: [1, 0, 0, 1], budget: .init(maximumBytes: 4)),
      layout: .init(
        dimensions: base.layout.dimensions, encoding: .unsignedInteger32, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger32),
      calibration: .identity, polarity: .lowValuesDark, geometry: base.geometry,
      sourceIdentity: identity())
    let original = source.storage
    await #expect(throws: MetalContractError.deviceScalarConversionInexact) {
      try await executor.executeScalarPlaneFloat32(
        request: self.request(source), maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    #expect(source.storage == original)
    #expect(try source.storedInteger(x: 0, y: 0, z: 0) == 16_777_217)
    let request = try request(base)
    let reservation = try ResourceReservationIdentity(opaqueIdentity: identity())
    // MainActor serial ordering guarantees cancellation before the child enters.
    let task = await MainActor.run {
      let task = Task { @MainActor in
        try await executor.executeScalarPlaneFloat32(
          request: request, maximumSampleCount: 1,
          ledger: ledger, reservationIdentity: reservation)
      }
      task.cancel()
      return task
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.lifetimeReservationCount == 1)
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  @Test("unrepresentable device arithmetic refuses instead of returning a plausible pixel")
  func arithmeticOverflow() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
    let mapping = try ScalarDisplayPipeline(
      mapping: .lookupTable(
        .init(
          table: .init(
            inputOrigin: -1e20, inputStep: 1e-30, values: [0, 1], interpolation: .linear),
          outputRange: .normalized)))
    await #expect(throws: MetalContractError.readbackValueInvalid) {
      try await executor.executeScalarPlaneFloat32(
        request: request(source, mapping: .intensity(mapping)), maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    let unrepresentableSpan = try ScalarDisplayPipeline(
      mapping: .transferFunction(
        .init(
          controlPoints: [.init(scalar: -3e38, output: 0), .init(scalar: 3e38, output: 1)],
          outputRange: .normalized)))
    await #expect(throws: MetalContractError.deviceScalarConversionNotFinite) {
      try await executor.executeScalarPlaneFloat32(
        request: request(source, mapping: .intensity(unrepresentableSpan)), maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  @Test("a shared executor repeats plane work with balanced reservations and stable outputs")
  func repeatedExecution() async throws {
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    let source = try PH03Fixture.volume(
      dimensions: (2, 2, 2), values: [0, 30, 60, 90, 120, 150, 180, 210])
    let request = try request(source, origin: (0.25, 0.25, 0.5))
    var baseline: RenderReadback?
    for _ in 0..<100 {
      let observation = try await executor.executeScalarPlaneFloat32(
        request: request, maximumSampleCount: 1,
        ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
      guard case .offscreenReadback(let readback) = observation.result.output else {
        Issue.record("missing readback")
        return
      }
      if let baseline { #expect(readback == baseline) } else { baseline = readback }
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.lifetimeReservationCount == 100)
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.activeReservationCount == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  private func compare(_ executor: MetalVolumeExecutor, _ request: ScalarPlaneRenderRequest)
    async throws -> [Double]
  {
    let ledger = try ledger()
    let observed = try await executor.executeScalarPlaneFloat32(
      request: request, maximumSampleCount: 100_000,
      ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity()))
    let reference = try ReferenceScalarPlaneRenderer.render(
      request,
      budget: .init(
        maximumPixelCount: 10_000, maximumSampleCount: 100_000, maximumWorkingBytes: 1_000_000))
    guard case .offscreenReadback(let actual) = observed.result.output else {
      Issue.record("missing GPU readback")
      return []
    }
    let a = try components(actual)
    let b = try components(reference.readback)
    #expect(a.count == b.count)
    let error = zip(a, b).map { abs($0 - $1) }.max() ?? .infinity
    #expect(error < 0.000_01, "maximum component error \(error)")
    #expect(observed.result.requestIdentity == request.contentIdentity)
    #expect(observed.result.sourceFieldIdentity == request.sampling.field.fieldIdentity)
    #expect(
      observed.result.accountedSamples
        == UInt64(request.viewport.pixelCount * request.sampling.depth.sampleCount))
    #expect(observed.gpuExecutionDuration.nanoseconds > 0)
    #expect(observed.actualAllocatedBytes <= observed.accountedResourceBytes)
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
    return a
  }

  private func request(
    _ volume: NativeScalarVolume, origin: (Double, Double, Double) = (0, 0, 0),
    spacing: Double = 1, columns: Int = 1, rows: Int = 1, depth: ScalarSamplingDepth? = nil,
    interpolation: ScalarInterpolation = .linear, values: ScalarSamplingValues = .stored,
    reduction: ScalarSampleReduction = .mean, mapping: ScalarPlaneMapping? = nil,
    encoding: RenderColorEncoding = .linearSRGB,
    coverage: ScalarPlaneOutputCoverage = .weightedCoverage,
    background: RenderLinearRGBA? = nil, profile: RenderOutputProfile = .linearPremultipliedRGBA64,
    intent: RenderOutputIntent = .offscreenReadback
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: .init(
        field: .init(sourceVolume: volume),
        grid: .init(
          frame: .init(
            origin: .init(x: origin.0, y: origin.1, z: origin.2),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1)),
          columns: columns, rows: rows, columnSpacing: spacing, rowSpacing: spacing),
        depth: depth ?? .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
        interpolation: interpolation,
        values: values, reduction: reduction),
      mapping: mapping
        ?? .intensity(
          .init(mapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)))),
      mappingColorEncoding: encoding, coverage: coverage,
      background: background ?? .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: profile, outputIntent: intent)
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
