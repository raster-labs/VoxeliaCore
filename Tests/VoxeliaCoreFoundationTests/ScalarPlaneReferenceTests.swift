// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Scalar plane reference rendering")
struct ScalarPlaneReferenceTests {
  @Test("wide sources retain adjacent integers and explicit display encoding")
  func wideSourceAndEncoding() throws {
    let source = try volume([16_777_217, 16_777_218])
    let sampling = try sample(source, columns: 3, origin: .init(x: 0, y: 0, z: 0), spacing: 0.5)
    let mapping = try ScalarDisplayMapping.window(
      .init(centre: 16_777_217.5, width: 1, function: .linearExact))
    let request = try request(
      sampling, mapping: mapping, encoding: .iecSRGB, profile: .displayPremultipliedRGBA8)
    let rendered = try render(request)
    #expect(try bytes(rendered.readback) == [0, 0, 0, 255, 128, 128, 128, 255, 255, 255, 255, 255])
    #expect(rendered.requestIdentity == request.contentIdentity && rendered.admittedSamples == 3)
    #expect(try render(request).readback.contentIdentity == rendered.readback.contentIdentity)
    let linear = try render(
      self.request(
        sampling, mapping: mapping, encoding: .linearSRGB, profile: .displayPremultipliedRGBA8))
    #expect(try bytes(linear.readback)[4] == 188)
    #expect(linear.requestIdentity != rendered.requestIdentity)
    #expect(try source.storedInteger(x: 0, y: 0, z: 0) == 16_777_217)
  }

  @Test("calibrated projection precedes display mapping, including negative slopes")
  func projectionOrder() throws {
    let source = try volume(
      [0, 100], dimensions: (1, 1, 2), calibration: .init(slope: -2, intercept: 100))
    let mapping = try ScalarDisplayMapping.window(
      .init(centre: 0, width: 200, function: .linearExact))
    for (mode, expected) in [(ScalarSampleReduction.maximum, 1.0), (.minimum, 0), (.mean, 0.5)] {
      let sampling = try sample(
        source, columns: 1, origin: .init(x: 0, y: 0, z: 0),
        depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: 2), values: .calibrated,
        reduction: mode)
      let result = try render(request(sampling, mapping: mapping))
      #expect(try channels(result.readback) == [expected, expected, expected, 1])
    }
    let identity = try ScalarValueDomainIdentity(
      opaqueIdentity: .init(
        domain: VoxeliaDigestDomain("voxelia.tests.plane.values.v1"), canonicalPayload: [1]))
    let domain = try ScalarValueDomainDescriptor(identity: identity, unit: nil, provenance: nil)
    let pipeline = try ScalarValuePipeline(
      inputDomain: domain, outputDomain: domain,
      transform: .lookupTable(
        .init(inputOrigin: 0, inputStep: 1, values: [0, 100, 400], interpolation: .linear)))
    let transformed = try sample(
      volume([0, 2]), columns: 1, origin: .init(x: 0.5, y: 0, z: 0), values: .pipeline(pipeline))
    let nonlinear = try ScalarDisplayMapping.window(
      .init(centre: 100, width: 100, function: .sigmoid))
    let result = try render(request(transformed, mapping: nonlinear))
    // Each source corner maps through [0,100,400], then interpolation gives
    // 200 and the sigmoid gives logistic(4). Transform-after-interpolation
    // would incorrectly produce 100 (mid-grey).
    #expect(abs(try channels(result.readback)[0] - 0.9820137900379085) < 1e-14)
  }

  @Test("padding, coverage and background compose in linear premultiplied space")
  func coverageAndBackground() throws {
    let source = try volume([0, 100], exclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
    let sampling = try sample(source, columns: 1, origin: .init(x: 0.5, y: 0, z: 0))
    let mapping = try ScalarDisplayMapping.window(
      .init(centre: 100, width: 100, function: .linearExact))
    let weighted = try render(request(sampling, mapping: mapping, coverage: .weightedCoverage))
    #expect(try channels(weighted.readback) == [0.25, 0.25, 0.25, 0.5])
    let opaque = try render(request(sampling, mapping: mapping, coverage: .includedOpaque))
    #expect(try channels(opaque.readback) == [0.5, 0.5, 0.5, 1])
    let background = try RenderLinearRGBA(red: 0, green: 0, blue: 1, opacity: 0.5)
    let composed = try render(
      request(sampling, mapping: mapping, coverage: .weightedCoverage, background: background))
    #expect(try channels(composed.readback) == [0.25, 0.25, 0.5, 0.75])
    for point in [try FinitePoint3D(x: 0, y: 0, z: 0), try .init(x: -2, y: 0, z: 0)] {
      let absent = try sample(source, columns: 1, origin: point)
      #expect(
        try channels(render(request(absent, mapping: mapping, background: background)).readback)
          == [0, 0, 0.5, 0.5])
    }
  }

  @Test("window variants, lookup and transfer mapping preserve explicit polarity")
  func displayMappings() throws {
    let sampling = try sample(volume([0, 1, 2]), columns: 3, origin: .init(x: 0, y: 0, z: 0))
    let cases: [(ScalarDisplayMapping, [Double])] = [
      (.window(try .init(centre: 1, width: 1, function: .linear)), [0, 1, 1]),
      (.window(try .init(centre: 1, width: 2, function: .linearExact)), [0, 0.5, 1]),
      (
        .window(try .init(centre: 1, width: 4, function: .sigmoid)),
        [0.2689414213699951, 0.5, 0.7310585786300049]
      ),
      (
        .lookupTable(
          try .init(
            table: .init(
              inputOrigin: 0, inputStep: 1, values: [0, 0.2, 1], interpolation: .nearest),
            outputRange: .normalized, polarity: .lowValuesBright)), [1, 0.8, 0]
      ),
      (
        .transferFunction(
          try .init(
            controlPoints: [.init(scalar: 0, output: 0), .init(scalar: 2, output: 1)],
            outputRange: .normalized, polarity: .lowValuesBright)), [1, 0.5, 0]
      ),
    ]
    for (mapping, expected) in cases {
      let actual = try channels(render(request(sampling, mapping: mapping)).readback)
      for index in 0..<3 {
        #expect(abs(actual[index * 4] - expected[index]) < 1e-14)
        #expect(actual[index * 4 + 3] == 1)
      }
    }
  }

  @Test("admission bounds both live payloads and refuses display redirection or overflow")
  func admission() throws {
    let sampling = try sample(volume([1]), columns: 2, origin: .init(x: 0, y: 0, z: 0))
    let mapping = try ScalarDisplayMapping.window(
      .init(centre: 1, width: 2, function: .linearExact))
    let request = try request(sampling, mapping: mapping)
    let exactBytes = 2 * (MemoryLayout<ScalarSample?>.stride + 32)
    let admitted = try ScalarPlaneReferenceAdmission(
      request: request,
      budget: .init(maximumPixelCount: 2, maximumSampleCount: 2, maximumWorkingBytes: exactBytes))
    #expect(admitted.outputBytes == 64 && admitted.workingPayloadBytes == exactBytes)
    #expect(admitted.requestIdentity == request.contentIdentity)
    for (budget, error) in [
      (
        try ScalarPlaneReferenceBudget(
          maximumPixelCount: 1, maximumSampleCount: 2, maximumWorkingBytes: exactBytes),
        ScalarPlaneContractError.pixelBudgetExceeded
      ),
      (
        try .init(maximumPixelCount: 2, maximumSampleCount: 1, maximumWorkingBytes: exactBytes),
        .sampleBudgetExceeded
      ),
      (
        try .init(maximumPixelCount: 2, maximumSampleCount: 2, maximumWorkingBytes: exactBytes - 1),
        .workingByteBudgetExceeded
      ),
    ] {
      #expect(throws: error) { try ReferenceScalarPlaneRenderer.render(request, budget: budget) }
    }
    for intent in [RenderOutputIntent.presentationOnly, .presentationAndReadback] {
      #expect(throws: ScalarPlaneContractError.unsupportedReferenceOutput) {
        try render(self.request(sampling, mapping: mapping, intent: intent))
      }
    }
    #expect(throws: ScalarPlaneContractError.invalidBudget) {
      try ScalarPlaneReferenceBudget(
        maximumPixelCount: -1, maximumSampleCount: 1, maximumWorkingBytes: 56)
    }
    #expect(throws: ScalarPlaneContractError.unsupportedReferenceOutput) {
      try render(
        self.request(
          sampling, mapping: mapping,
          profile: .init(colorEncoding: .iecSRGB, componentEncoding: .binary64LittleEndian)))
    }
    let hugeDepth = try sample(
      volume([1]), columns: 2, origin: .init(x: 0, y: 0, z: 0),
      depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: Int.max))
    #expect(throws: ScalarPlaneContractError.workOverflow) {
      try ScalarPlaneReferenceAdmission(
        request: self.request(hugeDepth, mapping: mapping),
        budget: .init(
          maximumPixelCount: Int.max, maximumSampleCount: Int.max, maximumWorkingBytes: Int.max))
    }
    #expect(throws: ScalarPlaneContractError.mappingRangeMustBeNormalized) {
      try self.request(
        sampling,
        mapping: .window(
          .init(
            centre: 1, width: 2, function: .linearExact,
            outputRange: .init(lowerBound: 0, upperBound: 255))))
    }
  }

  @Test("cancellation suppresses output and new refusal identities are stable and unique")
  func cancellationAndRefusals() async throws {
    let sampling = try sample(volume([1]), columns: 1, origin: .init(x: 0, y: 0, z: 0))
    let request = try request(
      sampling, mapping: .window(.init(centre: 1, width: 2, function: .linearExact)))
    let task = Task {
      unsafe withUnsafeCurrentTask { task in unsafe task?.cancel() }
      return try render(request)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let errors: [ScalarPlaneContractError] = [
      .mappingRangeMustBeNormalized, .invalidBudget, .workOverflow,
      .pixelBudgetExceeded, .sampleBudgetExceeded, .workingByteBudgetExceeded,
      .unsupportedReferenceOutput, .invalidMappedIntensity,
    ]
    #expect(errors.map(ScalarPlaneRefusalRegistry.identity(for:)) == ScalarPlaneRefusalRegistry.all)
    #expect(ScalarPlaneRefusalRegistry.all.map(\.code) == (1...8).map { "VOX-PLN-00" + String($0) })
    let codes =
      ScalarPlaneRefusalRegistry.all + ScalarPresentationRefusalRegistry.all
      + RenderingRefusalRegistry.all + CPURefusalRegistry.all + ImagingRefusalRegistry.all
    #expect(Set(codes.map(\.code)).count == codes.count)
  }

  @Test("integer output resolves exact half ties with explicit identity-bearing rounding")
  func integerOutputRounding() throws {
    for (profile, maximum) in [
      (RenderOutputProfile.displayPremultipliedRGBA8, 255.0),
      (.displayPremultipliedRGBA16, 65535.0),
    ] {
      let sampling = try sample(
        volume([0, 1, 2, 3, 4, 5]), columns: 6, origin: .init(x: 0, y: 0, z: 0))
      let mapping = try ScalarDisplayMapping.lookupTable(
        .init(
          table: .init(
            inputOrigin: 0, inputStep: 1,
            values: [0, 0.5 / maximum, 1.5 / maximum, 2.5 / maximum, 0.5, 1],
            interpolation: .nearest), outputRange: .normalized))
      var identities = Set<VoxeliaDigest>()
      for (rounding, expected) in [
        (ScalarPlaneOutputRounding.nearestEven, [0, 0, 2, 2, Int(maximum / 2) + 1, Int(maximum)]),
        (.nearestAwayFromZero, [0, 1, 2, 3, Int(maximum / 2) + 1, Int(maximum)]),
      ] {
        let request = try request(
          sampling, mapping: mapping, encoding: .iecSRGB, profile: profile, rounding: rounding)
        let result = try render(request)
        identities.insert(request.contentIdentity)
        let data = try bytes(result.readback)
        let width = profile.componentEncoding.bytesPerComponent
        #expect(data.count == 24 * width)
        for pixel in 0..<6 {
          for channel in 0..<4 {
            let at = (pixel * 4 + channel) * width
            let value = Int(data[at]) + (width == 2 ? Int(data[at + 1]) * 256 : 0)
            #expect(value == (channel == 3 ? Int(maximum) : expected[pixel]))
          }
        }
        if width == 2 { #expect(Array(data[32..<34]) == [0, 128]) }
      }
      #expect(identities.count == 2)
    }
  }

  @Test("all unsigned 16-bit output levels survive normalized lookup and little-endian storage")
  func exhaustiveSixteenBitOutput() throws {
    let values = (0...65535).map(UInt32.init)
    let sampling = try sample(
      volume(values), columns: values.count, origin: .init(x: 0, y: 0, z: 0))
    let mapping = try ScalarDisplayMapping.lookupTable(
      .init(
        table: .init(
          inputOrigin: 0, inputStep: 1,
          values: values.map { Double($0) / 65535 }, interpolation: .nearest),
        outputRange: .normalized))
    let request = try request(
      sampling, mapping: mapping, encoding: .iecSRGB,
      profile: .displayPremultipliedRGBA16, rounding: .nearestAwayFromZero)
    let count = values.count
    let budget = try ScalarPlaneReferenceBudget(
      maximumPixelCount: count, maximumSampleCount: count,
      maximumWorkingBytes: count * (MemoryLayout<ScalarSample?>.stride + 8))
    let result = try ReferenceScalarPlaneRenderer.render(request, budget: budget)
    let output = try bytes(result.readback)
    var mismatches = 0
    for pixel in 0..<count {
      for channel in 0..<4 {
        let at = pixel * 8 + channel * 2
        let value = Int(output[at]) + Int(output[at + 1]) * 256
        if value != (channel == 3 ? 65535 : pixel) { mismatches += 1 }
      }
    }
    #expect(mismatches == 0)
    #expect(result.workingPayloadBytes == budget.maximumWorkingBytes)
    #expect(result.readback.profile.bytesPerPixel == 8)
  }

  @Test("output lookup follows reduction and classification with explicit range and polarity")
  func orderedOutputLookup() throws {
    let sampling = try sample(
      volume([0, 2], dimensions: (1, 1, 2)), columns: 1, origin: .init(x: 0, y: 0, z: 0),
      depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: 2))
    let mapping = try ScalarDisplayMapping.window(
      .init(centre: 1, width: 2, function: .linearExact))
    let lookup = try ScalarLookupDisplayMapping(
      table: .init(inputOrigin: 0, inputStep: 0.5, values: [0, 0.25, 1], interpolation: .linear),
      outputRange: .normalized)
    let pipeline = try ScalarDisplayPipeline(mapping: mapping, postLookup: lookup)
    let baseline = try request(sampling, mapping: mapping)
    let plain = try ScalarPlaneRenderRequest(
      sampling: sampling, displayPipeline: .init(mapping: mapping),
      mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    let composed = try ScalarPlaneRenderRequest(
      sampling: sampling, displayPipeline: pipeline,
      mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    #expect(plain.contentIdentity == baseline.contentIdentity)
    #expect(composed.contentIdentity != plain.contentIdentity)
    #expect(try channels(render(composed).readback) == [0.25, 0.25, 0.25, 1])
    #expect(try channels(render(plain).readback) == [0.5, 0.5, 0.5, 1])
    let inverted = try ScalarDisplayPipeline(
      mapping: mapping,
      postLookup: .init(table: lookup.table, outputRange: .normalized, polarity: .lowValuesBright))
    #expect(try inverted.apply(to: 1) == 0.75)
    #expect(inverted.contentIdentity != pipeline.contentIdentity)
    #expect(throws: ScalarPresentationContractError.nonFiniteMappingInput) {
      try pipeline.apply(to: .nan)
    }
    let unnormalized = try ScalarDisplayPipeline(
      mapping: mapping,
      postLookup: .init(
        table: .init(inputOrigin: 0, inputStep: 1, values: [0, 255], interpolation: .nearest),
        outputRange: .init(lowerBound: 0, upperBound: 255)))
    #expect(throws: ScalarPlaneContractError.mappingRangeMustBeNormalized) {
      try ScalarPlaneRenderRequest(
        sampling: sampling, displayPipeline: unnormalized,
        mappingColorEncoding: .linearSRGB, coverage: .includedOpaque,
        background: .init(red: 0, green: 0, blue: 0, opacity: 0),
        outputProfile: .displayPremultipliedRGBA8, outputIntent: .offscreenReadback)
    }
  }

  @Test("all integral 16-bit intermediate values compose through a scaled output lookup")
  func exhaustiveOutputLookupComposition() throws {
    let count = 65536
    let tableCount = 4096
    let values = (0..<count).map(UInt32.init)
    let sampling = try sample(volume(values), columns: count, origin: .init(x: 0, y: 0, z: 0))
    let firstEntries = (0..<count).map { ($0 * 257 + 19) % count }
    let lastEntries = (0..<tableCount).map { ($0 * 131 + 7) % count }
    let first = try ScalarDisplayMapping.lookupTable(
      .init(
        table: .init(
          inputOrigin: 0, inputStep: 1,
          values: firstEntries.map(Double.init), interpolation: .nearest),
        outputRange: .init(lowerBound: 0, upperBound: 65535)))
    let second = try ScalarLookupDisplayMapping(
      table: .init(
        inputOrigin: 0, inputStep: 65535.0 / Double(tableCount - 1),
        values: lastEntries.map { Double($0) / 65535 }, interpolation: .nearest),
      outputRange: .normalized)
    let request = try ScalarPlaneRenderRequest(
      sampling: sampling, displayPipeline: .init(mapping: first, postLookup: second),
      mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
      background: .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: .displayPremultipliedRGBA16, outputIntent: .offscreenReadback,
      rounding: .nearestAwayFromZero)
    let result = try ReferenceScalarPlaneRenderer.render(
      request,
      budget: .init(
        maximumPixelCount: count, maximumSampleCount: count,
        maximumWorkingBytes: count * (MemoryLayout<ScalarSample?>.stride + 8)))
    let output = try bytes(result.readback)
    var mismatches = 0
    for pixel in 0..<count {
      // Independent integer-rational oracle; no Core lookup or normalization
      // participates in choosing the expected table entry.
      let entry = (pixel * 257 + 19) % count
      let index = (2 * entry * (tableCount - 1) + 65535) / (2 * 65535)
      let expected = (index * 131 + 7) % count
      for channel in 0..<4 {
        let offset = pixel * 8 + channel * 2
        let actual = Int(output[offset]) + 256 * Int(output[offset + 1])
        if actual != (channel == 3 ? 65535 : expected) { mismatches += 1 }
      }
    }
    #expect(mismatches == 0)
  }

  @Test("independent RGB tables retain origins, mixed entry precision and exact integer output")
  func indexedColorTables() throws {
    let inputs: [UInt32] = [0, 5, 6, 7, 8, 20]
    let sampling = try sample(
      volume(inputs), columns: inputs.count, origin: .init(x: 0, y: 0, z: 0))
    let redEntries = [255, 0, 128]
    let greenEntries = [1000, 32768]
    let blueEntries = [0, 65535, 16384, 32768]
    let red = try colorTable(origin: 5, entries: redEntries, maximum: 255)
    let green = try colorTable(origin: 6, entries: greenEntries, maximum: 65535)
    let blue = try colorTable(origin: 5, entries: blueEntries, maximum: 65535)
    let mapping = try ScalarPlaneRGBMapping(red: red, green: green, blue: blue)
    let swapped = try ScalarPlaneRGBMapping(red: green, green: red, blue: blue)
    #expect(mapping.contentIdentity != swapped.contentIdentity)
    for profile in [RenderOutputProfile.displayPremultipliedRGBA8, .displayPremultipliedRGBA16] {
      let request = try ScalarPlaneRenderRequest(
        sampling: sampling, mapping: .rgb(mapping), mappingColorEncoding: .iecSRGB,
        coverage: .includedOpaque, background: .init(red: 0, green: 0, blue: 0, opacity: 0),
        outputProfile: profile, outputIntent: .offscreenReadback, rounding: .nearestAwayFromZero)
      let result = try render(request)
      let output = try bytes(result.readback)
      let stride = profile.componentEncoding.bytesPerComponent
      let maximum = stride == 1 ? 255 : 65535
      for (pixel, input) in inputs.enumerated() {
        for (channel, origin, entries, divisor) in [
          (0, 5, redEntries, 255), (1, 6, greenEntries, 65535), (2, 5, blueEntries, 65535),
        ] {
          let entry = entries[min(entries.count - 1, max(0, Int(input) - origin))]
          let expected = (2 * entry * maximum + divisor) / (2 * divisor)
          let offset = pixel * 4 * stride + channel * stride
          let actual = Int(output[offset]) + (stride == 2 ? 256 * Int(output[offset + 1]) : 0)
          #expect(actual == expected)
        }
        let alphaOffset = pixel * 4 * stride + 3 * stride
        #expect(output[alphaOffset] == 255)
        if stride == 2 { #expect(output[alphaOffset + 1] == 255) }
      }
      // RGB classification adds no duplicate sampling array or full-image pass.
      #expect(result.admittedSamples == inputs.count)
      #expect(
        result.workingPayloadBytes == inputs.count
          * (MemoryLayout<ScalarSample?>.stride + 4 * stride))
    }
  }

  @Test("color coverage uses linear composition and normalized channel contracts")
  func indexedColorCoverageAndAdmission() throws {
    let sampling = try sample(
      volume([0, 2], exclusion: .init(inclusiveLowerBound: 0, upperBound: 0)),
      columns: 1, origin: .init(x: 0.5, y: 0, z: 0))
    let red = try colorTable(origin: 0, entries: [1], maximum: 1)
    let green = try colorTable(origin: 0, entries: [0], maximum: 1)
    let blue = try colorTable(origin: 0, entries: [1], maximum: 2)
    let mapping = try ScalarPlaneRGBMapping(red: red, green: green, blue: blue)
    for encoding in [RenderColorEncoding.linearSRGB, .iecSRGB] {
      let request = try ScalarPlaneRenderRequest(
        sampling: sampling, mapping: .rgb(mapping), mappingColorEncoding: encoding,
        coverage: .weightedCoverage, background: .init(red: 0, green: 0, blue: 1, opacity: 0.5),
        outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
      let output = try channels(render(request).readback)
      #expect(output[0] == 0.5 && output[1] == 0 && output[3] == 0.75)
      let expectedBlue = encoding == .linearSRGB ? 0.5 : 0.3570205702411163
      #expect(abs(output[2] - expectedBlue) < 1e-14)
    }
    let unnormalized = try ScalarDisplayPipeline(
      mapping: .window(
        .init(
          centre: 1, width: 1, function: .linear,
          outputRange: .init(lowerBound: 0, upperBound: 255))))
    for channels in [
      (unnormalized, green, blue), (red, unnormalized, blue), (red, green, unnormalized),
    ] {
      #expect(throws: ScalarPlaneContractError.mappingRangeMustBeNormalized) {
        try ScalarPlaneRGBMapping(red: channels.0, green: channels.1, blue: channels.2)
      }
    }
  }

  private func colorTable(origin: Int, entries: [Int], maximum: Int) throws -> ScalarDisplayPipeline
  {
    try .init(
      mapping: .lookupTable(
        .init(
          table: .init(
            inputOrigin: Double(origin), inputStep: 1,
            values: entries.map { Double($0) / Double(maximum) }, interpolation: .nearest),
          outputRange: .normalized)))
  }

  private func request(
    _ sampling: ScalarGridSamplingRequest, mapping: ScalarDisplayMapping,
    encoding: RenderColorEncoding = .linearSRGB,
    coverage: ScalarPlaneOutputCoverage = .includedOpaque,
    background: RenderLinearRGBA? = nil, profile: RenderOutputProfile = .linearPremultipliedRGBA64,
    intent: RenderOutputIntent = .offscreenReadback,
    rounding: ScalarPlaneOutputRounding = .nearestEven
  ) throws -> ScalarPlaneRenderRequest {
    try .init(
      sampling: sampling, displayMapping: mapping, mappingColorEncoding: encoding,
      coverage: coverage,
      background: background ?? .init(red: 0, green: 0, blue: 0, opacity: 0),
      outputProfile: profile, outputIntent: intent, rounding: rounding)
  }
  private func render(_ request: ScalarPlaneRenderRequest) throws -> ScalarPlaneReferenceResult {
    try ReferenceScalarPlaneRenderer.render(
      request,
      budget: .init(maximumPixelCount: 1024, maximumSampleCount: 4096, maximumWorkingBytes: 65536))
  }
  private func sample(
    _ volume: NativeScalarVolume, columns: Int, origin: FinitePoint3D, spacing: Double = 1,
    depth: ScalarSamplingDepth? = nil, values: ScalarSamplingValues = .stored,
    reduction: ScalarSampleReduction = .mean
  ) throws -> ScalarGridSamplingRequest {
    try .init(
      field: .init(sourceVolume: volume),
      grid: .init(
        frame: .init(
          origin: origin,
          xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0),
          zAxis: .init(x: 0, y: 0, z: 1)),
        columns: columns, rows: 1, columnSpacing: spacing, rowSpacing: 1),
      depth: depth ?? .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .linear,
      values: values, reduction: reduction)
  }
  private func volume(
    _ values: [UInt32], dimensions: (Int, Int, Int)? = nil,
    calibration: LinearCalibration = .identity,
    exclusion: ScalarStoredValueExclusion = .none
  ) throws -> NativeScalarVolume {
    let base = try PH03Fixture.volume(
      dimensions: dimensions ?? (values.count, 1, 1),
      values: [UInt8](repeating: 0, count: values.count))
    let bytes = values.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
    }
    return try .init(
      storage: .init(copying: bytes, budget: .init(maximumBytes: bytes.count)),
      layout: .init(
        dimensions: base.layout.dimensions, encoding: .unsignedInteger32, components: [.scalar]),
      byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger32),
      calibration: calibration,
      polarity: .lowValuesDark, geometry: base.geometry, sourceIdentity: base.sourceIdentity,
      storedValueExclusion: exclusion)
  }
  private func bytes(_ readback: RenderReadback) throws -> [UInt8] {
    try (0..<readback.storage.count).map { try readback.storage.byte(at: $0) }
  }
  private func channels(_ readback: RenderReadback) throws -> [Double] {
    let data = try bytes(readback)
    return stride(from: 0, to: data.count, by: 8).map { start in
      var word: UInt64 = 0
      for byte in 0..<8 { word |= UInt64(data[start + byte]) << (byte * 8) }
      return Double(bitPattern: word)
    }
  }
}
