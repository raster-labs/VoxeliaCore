// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaExecution
import VoxeliaStorage

/// Gradient-confidence headlight successor: the physical-gradient headlight
/// accepts a consumer-supplied confidence ramp and stencil radius so that
/// acquisition noise no longer composites into grain, with a CPU oracle for
/// lit output and a deterministic synthetic grain witness.
@Suite("Gradient-confidence headlight", .serialized)
struct GradientConfidenceHeadlightTests {
  // MARK: - Contract

  @Test("policy validates its domain and is identity-bearing")
  func policyContract() throws {
    let ramp = try RenderHeadlightPolicy(gradientConfidenceRamp: 150, gradientStencilRadius: 2)
    let sameRamp = try RenderHeadlightPolicy(gradientConfidenceRamp: 150, gradientStencilRadius: 2)
    let otherRamp = try RenderHeadlightPolicy(gradientConfidenceRamp: 250, gradientStencilRadius: 2)
    let otherRadius = try RenderHeadlightPolicy(gradientConfidenceRamp: 150, gradientStencilRadius: 1)
    #expect(ramp == sameRamp)
    #expect(ramp.contentIdentity == sameRamp.contentIdentity)
    #expect(ramp.contentIdentity != otherRamp.contentIdentity)
    #expect(ramp.contentIdentity != otherRadius.contentIdentity)
    let zero = try RenderHeadlightPolicy(gradientConfidenceRamp: -0.0, gradientStencilRadius: 1)
    #expect(zero.gradientConfidenceRamp.sign == .plus)

    for (rampValue, radius) in [
      (-1.0, 1), (Double.nan, 1), (Double.infinity, 1), (10.0, 0), (10.0, 5),
    ] {
      #expect(throws: RenderingContractError.invalidHeadlightPolicy) {
        try RenderHeadlightPolicy(gradientConfidenceRamp: rampValue, gradientStencilRadius: radius)
      }
    }
    #expect(RenderingRefusalRegistry.identity(for: .invalidHeadlightPolicy).code == "VOX-REN-051")
    #expect(CPURefusalRegistry.identity(for: .invalidHeadlightPlan).code == "VOX-CPU-016")
    #expect(throws: CPUContractError.invalidHeadlightPlan) {
      try ReferenceHeadlightPlan(gradientConfidenceRamp: -1, gradientStencilRadius: 1)
    }
  }

  @Test("scene identity is preserved without a policy and bound with one")
  func sceneIdentity() throws {
    let fixture = try Fixture.make(size: 8)
    let lit = try RenderScene(
      volume: fixture.volume,
      camera: fixture.camera,
      transferFunction: fixture.renderTransfer,
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0),
      lighting: .physicalGradientHeadlight
    )
    let policy = try RenderHeadlightPolicy(gradientConfidenceRamp: 40, gradientStencilRadius: 2)
    let bound = try RenderScene(
      volume: fixture.volume,
      camera: fixture.camera,
      transferFunction: fixture.renderTransfer,
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0),
      lighting: .physicalGradientHeadlight,
      headlightPolicy: policy
    )
    #expect(lit.headlightPolicy == nil)
    #expect(bound.headlightPolicy == policy)
    #expect(bound.contentIdentity != lit.contentIdentity)
    #expect(throws: RenderingContractError.invalidHeadlightPolicy) {
      try RenderScene(
        volume: fixture.volume,
        camera: fixture.camera,
        transferFunction: fixture.renderTransfer,
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0),
        lighting: .none,
        headlightPolicy: policy
      )
    }

    let material = try RenderMaterialMapping(
      transferFunction: fixture.renderTransfer,
      scalarBinding: .calibratedValue
    )
    let materialWithPolicy = try RenderMaterialMapping(
      transferFunction: fixture.renderTransfer,
      scalarBinding: .calibratedValue,
      headlightPolicy: policy
    )
    let materialWithoutPolicy = try RenderMaterialMapping(
      transferFunction: fixture.renderTransfer,
      scalarBinding: .calibratedValue,
      headlightPolicy: nil
    )
    #expect(material.headlightPolicy == nil)
    #expect(material.contentIdentity == materialWithoutPolicy.contentIdentity)
    #expect(materialWithPolicy.headlightPolicy == policy)
    #expect(materialWithPolicy.contentIdentity != material.contentIdentity)
  }

  @Test("shader carries the governed confidence and stencil contract")
  func governedShaderContract() throws {
    let sourceURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Shaders/VoxeliaVolume.metal")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    for token in [
      "const float gradientConfidenceRamp = vectors[9].x;",
      "const float gradientStencilRadius = max(vectors[9].y, 1.0f);",
      "const float baseline = 2.0f * stencilRadius;",
      "if (gradientConfidenceRamp > 0.0f) {",
      "smoothstep(",
      "classified.xyz = mix(classified.xyz, shaded, confidence);",
      "classified.xyz = shaded;",
      "gradientAvailable && gradientMagnitude > 0.0001f",
    ] {
      #expect(source.contains(token), "missing shader token: \(token)")
    }
  }

  // MARK: - CPU/Metal parity for lit output

  @Test("lit Metal output matches the CPU oracle without a policy")
  func historicalParity() async throws {
    let fixture = try Fixture.make(size: 12)
    let error = try await fixture.maximumParityError(policy: nil)
    #expect(error <= 0.002, "maximum lit component error: \(error)")
  }

  @Test("lit Metal output matches the CPU oracle with a confidence policy")
  func policyParity() async throws {
    let fixture = try Fixture.make(size: 12)
    let policy = try RenderHeadlightPolicy(gradientConfidenceRamp: 40, gradientStencilRadius: 2)
    let error = try await fixture.maximumParityError(policy: policy)
    #expect(error <= 0.002, "maximum lit component error: \(error)")
  }

  @Test("preview stencil is optional, bounded and identity-bearing")
  func previewStencilIdentity() throws {
    let primary = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1)
    let dual = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      previewGradientStencilRadius: 2)
    let other = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      previewGradientStencilRadius: 3)
    #expect(primary.previewGradientStencilRadius == nil)
    #expect(primary.contentIdentity != dual.contentIdentity)
    #expect(dual.contentIdentity != other.contentIdentity)
    for radius in [0, 5] {
      #expect(throws: RenderingContractError.invalidHeadlightPolicy) {
        try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
          previewGradientStencilRadius: radius)
      }
    }
    let fixture = try Fixture.make(size: 12)
    let first = try fixture.scene(policy: dual)
    let second = try fixture.scene(policy: other)
    #expect(first.presentationContentIdentity != second.presentationContentIdentity)
    let quality = try fixture.quality(preview: false)
    let preview = try fixture.quality(preview: true)
    #expect(quality.contentIdentity != preview.contentIdentity)
    #expect(!quality.usesPreviewHeadlight && preview.usesPreviewHeadlight)
    #expect(quality.maximumTotalSamples == preview.maximumTotalSamples)
  }

  @Test("explicit preview shading matches the independent wider-stencil CPU oracle")
  func previewStencilParity() async throws {
    let fixture = try Fixture.make(size: 12)
    let policy = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      previewGradientStencilRadius: 2)
    #expect(try await fixture.maximumParityError(policy: policy, preview: true) <= 0.002)
    #expect(try await fixture.maximumParityError(policy: policy, preview: false) <= 0.002)
  }

  @Test("preview changes lighting only and restores historical full-detail pixels exactly")
  func previewRestoresPrimaryPixels() async throws {
    let fixture = try Fixture.make(size: 12)
    let dual = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      previewGradientStencilRadius: 2)
    let baseline = try await fixture.metalComponents(policy: nil)
    let before = try await fixture.metalComponents(policy: dual)
    let preview = try await fixture.metalComponents(policy: dual, preview: true)
    let after = try await fixture.metalComponents(policy: dual)
    #expect(baseline.map(\.bitPattern) == before.map(\.bitPattern))
    #expect(baseline.map(\.bitPattern) == after.map(\.bitPattern))
    #expect(preview != baseline)
    for index in stride(from: 3, to: baseline.count, by: 4) {
      #expect(baseline[index].bitPattern == preview[index].bitPattern)
    }
    let noAlternate = try await fixture.metalComponents(policy: nil, preview: true)
    #expect(noAlternate.map(\.bitPattern) == baseline.map(\.bitPattern))
  }

  @Test("zoom and orbit retain exact primary shading and preview opacity")
  func previewMotionSequence() async throws {
    let base = try Fixture.make(size: 12)
    let policy = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      previewGradientStencilRadius: 2)
    for zoom in [0.75, 1.0, 1.5] {
      for angle in [-0.25, 0, 0.31] {
        let camera = try ParallelRenderCamera(
          nearPlaneOrigin: FinitePoint3D(x: -0.125, y: 0.175, z: -0.5),
          columnDirection: UnitVector3D(x: cos(angle), y: 0, z: -sin(angle)),
          rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
          viewDirection: UnitVector3D(x: sin(angle), y: 0, z: cos(angle)),
          columnSpacing: 1 / zoom, rowSpacing: 1 / zoom, depth: 12)
        let fixture = base.withCamera(camera)
        let original = try await fixture.metalComponents(policy: nil)
        let moving = try await fixture.metalComponents(policy: policy, preview: true)
        let settled = try await fixture.metalComponents(policy: policy)
        #expect(original.map(\.bitPattern) == settled.map(\.bitPattern))
        for index in stride(from: 3, to: original.count, by: 4) {
          #expect(original[index].bitPattern == moving[index].bitPattern)
        }
      }
    }
  }

  // MARK: - Grain witness

  @Test("confidence ramp removes noise-driven shading grain but keeps surface shading")
  func grainWitness() throws {
    let fixture = try Fixture.make(size: 16)
    let unlit = try fixture.referenceImage(headlight: nil)
    let hard = try fixture.referenceImage(
      headlight: ReferenceHeadlightPlan(gradientConfidenceRamp: 0, gradientStencilRadius: 1)
    )
    // Noise of ±20 over a four-voxel baseline bounds the noise gradient near
    // 17 units per millimetre; a ramp of 120 leaves it below 6% confidence
    // while the sphere's 220-unit step keeps most of its shading.
    let ramped = try fixture.referenceImage(
      headlight: ReferenceHeadlightPlan(gradientConfidenceRamp: 120, gradientStencilRadius: 2)
    )
    // Interior: the noisy homogeneous slab in the lower half of the raster.
    // Unlit, the slab classifies to one constant colour, so its spread is the
    // floor of zero; the assertions therefore bound the ramped spread both
    // relative to hard shading and absolutely (below one percent of
    // full-scale luminance, invisible on an 8-bit display).
    let interior = fixture.interiorPixels
    let hardGrain = Fixture.luminanceSpread(hard, at: interior)
    let rampedGrain = Fixture.luminanceSpread(ramped, at: interior)
    let unlitGrain = Fixture.luminanceSpread(unlit, at: interior)
    #expect(unlitGrain < 0.001, "unlit slab must be flat: \(unlitGrain)")
    #expect(hardGrain > 0.02, "hard shading must reproduce grain: \(hardGrain)")
    #expect(rampedGrain < hardGrain / 8, "ramp must remove grain: \(rampedGrain) vs \(hardGrain)")
    #expect(rampedGrain < 0.01, "ramped interior must be below visible grain: \(rampedGrain)")
    // Surface: the sphere silhouette in the upper half keeps real shading.
    let surface = fixture.surfacePixels
    let unlitSurface = Fixture.meanLuminance(unlit, at: surface)
    let rampedSurface = Fixture.meanLuminance(ramped, at: surface)
    #expect(rampedSurface < unlitSurface * 0.9, "surface must remain shaded: \(rampedSurface) vs \(unlitSurface)")
  }

  // MARK: - Fixture

  /// Synthetic, deterministic volume: a bright sphere in the upper half over a
  /// homogeneous slab with pseudo-random noise (linear congruential) in the
  /// lower half. Values are independently generated; no imaging material.
  private struct Fixture {
    let volume: NativeScalarVolume
    let camera: ParallelRenderCamera
    let viewport: RenderViewport
    let renderTransfer: RenderTransferFunction
    let referenceTransfer: ReferenceTransferFunction
    let interiorPixels: [Int]
    let surfacePixels: [Int]

    static func make(size: Int) throws -> Fixture {
      let dimensions = try VolumeDimensions(x: size, y: size, z: size)
      var values = [UInt8](repeating: 0, count: dimensions.voxelCount)
      var state: UInt32 = 0x1234_5678
      func noise() -> Int {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Int(state >> 24) % 41 - 20  // -20...20
      }
      let centre = Double(size - 1) * 0.5
      let sphereCentreY = Double(size) * 0.25
      let radius = Double(size) * 0.2
      for z in 0..<size {
        for y in 0..<size {
          for x in 0..<size {
            let dx = Double(x) - centre
            let dy = Double(y) - sphereCentreY
            let dz = Double(z) - centre
            let inSphere = (dx * dx + dy * dy + dz * dz).squareRoot() <= radius
            let inSlab = y >= size / 2 && y < size - 1
            let value: Int
            if inSphere {
              value = 220
            } else if inSlab {
              value = 120 + noise()
            } else {
              value = 0
            }
            values[x + y * size + z * size * size] = UInt8(clamping: value)
          }
        }
      }
      let volume = try PH03Fixture.volume(dimensions: dimensions, values: values)
      let camera = try ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1,
        rowSpacing: 1,
        depth: Double(size)
      )
      let viewport = try RenderViewport(columns: size, rows: size)
      let points: [(Double, Double, Double, Double, Double)] = [
        (0, 0, 0, 0, 0),
        (60, 0, 0, 0, 0),
        (100, 0.9, 0.7, 0.6, 0.12),
        (140, 0.9, 0.7, 0.6, 0.12),
        (180, 0.9, 0.7, 0.6, 0),
        (255, 1, 1, 1, 0.8),
      ]
      let renderTransfer = try RenderTransferFunction(
        controlPoints: points.map {
          RenderTransferControlPoint(
            scalar: $0.0,
            value: try RenderLinearRGBA(red: $0.1, green: $0.2, blue: $0.3, opacity: $0.4)
          )
        }
      )
      let referenceTransfer = try ReferenceTransferFunction(
        controlPoints: points.map {
          ReferenceTransferControlPoint(
            scalar: $0.0,
            value: try ReferenceRGBA(red: $0.1, green: $0.2, blue: $0.3, opacity: $0.4)
          )
        }
      )
      var interior: [Int] = []
      var surface: [Int] = []
      for row in 0..<size {
        for column in 0..<size {
          let index = column + row * size
          if row >= size / 2 + 2 && row < size - 3 && column >= 2 && column < size - 2 {
            interior.append(index)
          }
          let dx = Double(column) - centre
          let dy = Double(row) - sphereCentreY
          let distance = (dx * dx + dy * dy).squareRoot()
          if distance >= radius * 0.55 && distance <= radius * 0.95 {
            surface.append(index)
          }
        }
      }
      return Fixture(
        volume: volume,
        camera: camera,
        viewport: viewport,
        renderTransfer: renderTransfer,
        referenceTransfer: referenceTransfer,
        interiorPixels: interior,
        surfacePixels: surface
      )
    }

    func referenceImage(headlight: ReferenceHeadlightPlan?) throws -> ReferenceImage {
      var rays = [FiniteRaySegment3D]()
      rays.reserveCapacity(viewport.pixelCount)
      for row in 0..<viewport.rows {
        for column in 0..<viewport.columns {
          rays.append(try camera.ray(column: column, row: row, viewport: viewport))
        }
      }
      return try ReferenceVolumeRenderer.render(
        volume: volume,
        rays: ParallelRayBundle(rays: rays),
        columns: viewport.columns,
        rows: viewport.rows,
        transferFunction: referenceTransfer,
        plan: ReferenceMarchPlan(stepLength: 0.5, referenceLength: 1),
        headlight: headlight
      )
    }

    func withCamera(_ camera: ParallelRenderCamera) -> Self {
      Self(volume: volume, camera: camera, viewport: viewport, renderTransfer: renderTransfer,
        referenceTransfer: referenceTransfer, interiorPixels: interiorPixels, surfacePixels: surfacePixels)
    }

    func scene(policy: RenderHeadlightPolicy?) throws -> RenderScene {
      let background = try RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      if let policy {
        return try RenderScene(volume: volume, camera: camera, transferFunction: renderTransfer,
          background: background, lighting: .physicalGradientHeadlight, headlightPolicy: policy)
      }
      return try RenderScene(volume: volume, camera: camera, transferFunction: renderTransfer,
        background: background, lighting: .physicalGradientHeadlight)
    }

    func quality(preview: Bool) throws -> RenderQualityCommitment {
      try RenderQualityCommitment(sampleStepLength: 0.5, referenceSampleLength: 1,
        maximumPixelCount: UInt64(viewport.pixelCount), maximumSamplesPerRay: UInt64(viewport.columns * 2),
        maximumTotalSamples: UInt64(viewport.pixelCount * viewport.columns * 2),
        presentationReconstructionRadius: 0, presentationHistoryWeight: 0,
        presentationRayRaster: nil, presentationHistoryMotionScale: nil,
        retainsPresentationHistory: false, usesPreviewHeadlight: preview)
    }

    func maximumParityError(policy: RenderHeadlightPolicy?, preview: Bool = false) async throws -> Double {
      let observed = try await metalComponents(policy: policy, preview: preview)
      let radius = preview ? policy?.previewGradientStencilRadius ?? policy?.gradientStencilRadius ?? 1
        : policy?.gradientStencilRadius ?? 1
      let reference = try referenceImage(headlight: ReferenceHeadlightPlan(
        gradientConfidenceRamp: policy?.gradientConfidenceRamp ?? 0, gradientStencilRadius: radius))
      let expected = reference.pixels.flatMap { [$0.red, $0.green, $0.blue, $0.opacity] }
      #expect(observed.count == expected.count)
      return zip(observed, expected).map { abs($0 - $1) }.max() ?? .infinity
    }

    func metalComponents(policy: RenderHeadlightPolicy?, preview: Bool = false) async throws -> [Double] {
      let scene = try scene(policy: policy)
      let request = try RenderRequest(
        scene: scene,
        viewport: viewport,
        quality: quality(preview: preview),
        outputProfile: .linearPremultipliedRGBA64,
        outputIntent: .offscreenReadback
      )
      let executor = try MetalVolumeExecutor()
      let ledger = BoundedResourceLedger(
        ledgerIdentity: try ResourceLedgerIdentity(
          opaqueIdentity: VoxeliaOpaqueIdentity(
            domain: VoxeliaDigestDomain("voxelia.tests.gch.metal-ledger.v1"),
            canonicalPayload: [1]
          )
        ),
        budget: try ResourceBudget(
          maximumResidentBytes: 64 * 1_024 * 1_024,
          allocationGranularityBytes: 16 * 1_024
        )
      )
      let observation = try await executor.execute(
        request: request,
        ledger: ledger,
        reservationIdentity: ResourceReservationIdentity(
          opaqueIdentity: VoxeliaOpaqueIdentity(
            domain: VoxeliaDigestDomain("voxelia.tests.gch.metal-reservation.v1"),
            canonicalPayload: [policy == nil ? 0 : 1]
          )
        )
      )
      return try Fixture.components(from: observation.result)
    }

    static func components(from result: RenderResult) throws -> [Double] {
      let readback: RenderReadback
      switch result.output {
      case .offscreenReadback(let value), .presentationAndReadback(let value):
        readback = value
      case .presentationCompleted:
        return []
      }
      var components = [Double]()
      components.reserveCapacity(readback.viewport.pixelCount * 4)
      let byteCount = readback.storage.count
      var offset = 0
      while offset + 8 <= byteCount {
        var pattern: UInt64 = 0
        for byteIndex in 0..<8 {
          pattern |= UInt64(try readback.storage.byte(at: offset + byteIndex)) << (8 * UInt64(byteIndex))
        }
        components.append(Double(bitPattern: pattern))
        offset += 8
      }
      return components
    }

    static func luminance(_ image: ReferenceImage, at index: Int) -> Double {
      let pixel = image.pixels[index]
      return 0.2126 * pixel.red + 0.7152 * pixel.green + 0.0722 * pixel.blue
    }

    static func meanLuminance(_ image: ReferenceImage, at indices: [Int]) -> Double {
      indices.reduce(0) { $0 + luminance(image, at: $1) } / Double(max(1, indices.count))
    }

    /// Mean absolute deviation from the mean luminance over the given pixels.
    static func luminanceSpread(_ image: ReferenceImage, at indices: [Int]) -> Double {
      let mean = meanLuminance(image, at: indices)
      return indices.reduce(0) { $0 + abs(luminance(image, at: $1) - mean) }
        / Double(max(1, indices.count))
    }
  }
}
