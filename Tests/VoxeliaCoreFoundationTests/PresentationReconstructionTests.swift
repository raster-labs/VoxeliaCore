// SPDX-License-Identifier: MIT

import Foundation
import Testing
@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial

/// Presentation reconstruction successor: a quality commitment may carry an
/// edge-clamped box-average radius that the presentation pass applies while
/// it maps the ray raster onto the drawable. Rays, readbacks and every
/// historical identity are unchanged.
@Suite("Presentation reconstruction", .serialized)
struct PresentationReconstructionTests {
  // MARK: - Contract

  @Test("commitment validates the radius and is identity-bearing only when committed")
  func commitmentContract() throws {
    let historical = try Self.commitment()
    let zero = try Self.commitment(radius: 0)
    #expect(historical.presentationReconstructionRadius == 0)
    #expect(zero == historical)
    #expect(zero.contentIdentity == historical.contentIdentity)

    let one = try Self.commitment(radius: 1)
    let two = try Self.commitment(radius: 2)
    #expect(one.presentationReconstructionRadius == 1)
    #expect(one.contentIdentity != historical.contentIdentity)
    #expect(one.contentIdentity != two.contentIdentity)
    #expect(RenderQualityCommitment.maximumPresentationReconstructionRadius == 4)
    _ = try Self.commitment(radius: 4)
    for radius in [-1, 5, Int.max, Int.min] {
      #expect(throws: RenderingContractError.invalidPresentationReconstruction) {
        try Self.commitment(radius: radius)
      }
    }
    #expect(
      RenderingRefusalRegistry.identity(for: .invalidPresentationReconstruction).code
        == "VOX-REN-052"
    )
    #expect(
      RenderingRefusalRegistry.identity(
        for: .presentationReconstructionRequiresPresentationOnly
      ).code == "VOX-REN-053"
    )
  }

  @Test("a reconstruction is admitted only for a presentation-only request")
  func requestIntentContract() throws {
    let fixture = try Fixture.make()
    let reconstructed = try Self.commitment(radius: 1)
    let presented = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: reconstructed,
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(presented.quality.presentationReconstructionRadius == 1)
    let plain = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: Self.commitment(radius: 0),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(plain.contentIdentity != presented.contentIdentity)
    for intent in [RenderOutputIntent.offscreenReadback, .presentationAndReadback] {
      #expect(
        throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly
      ) {
        try RenderRequest(
          scene: fixture.scene,
          viewport: fixture.viewport,
          quality: reconstructed,
          outputProfile: .linearPremultipliedRGBA64,
          outputIntent: intent
        )
      }
      // Radius zero keeps every readback request admissible.
      _ = try RenderRequest(
        scene: fixture.scene,
        viewport: fixture.viewport,
        quality: Self.commitment(radius: 0),
        outputProfile: .linearPremultipliedRGBA64,
        outputIntent: intent
      )
    }
  }

  @Test("a higher quality rung never reconstructs more than a lower one")
  func rungOrder() throws {
    let lower = try RenderQualityCommitment(
      sampleStepLength: 1,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 100,
      maximumTotalSamples: 100_000,
      presentationReconstructionRadius: 1
    )
    let higherSmoother = try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 200,
      maximumTotalSamples: 200_000,
      presentationReconstructionRadius: 2
    )
    let higherSharper = try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 200,
      maximumTotalSamples: 200_000,
      presentationReconstructionRadius: 0
    )
    let budget = try RenderPolicyDuration(nanoseconds: 1_000_000)
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try RenderPolicyConfiguration(
        qualityRungs: [lower, higherSmoother],
        interactiveBudget: budget,
        settledBudget: budget,
        promotionEvidenceCount: 1,
        initialRungIndex: 0
      )
    }
    let ordered = try RenderPolicyConfiguration(
      qualityRungs: [lower, higherSharper],
      interactiveBudget: budget,
      settledBudget: budget,
      promotionEvidenceCount: 1,
      initialRungIndex: 0
    )
    #expect(ordered.qualityRungs.count == 2)
  }

  @Test("shader and executor carry the governed reconstruction contract")
  func governedSourceContract() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let shader = try String(
      contentsOf: root.appendingPathComponent("Shaders/VoxeliaVolume.metal"),
      encoding: .utf8
    )
    for token in [
      "const uint reconstructionRadius = counts[1].w;",
      "if (reconstructionRadius == 0u) {",
      "const int radius = int(min(reconstructionRadius, 4u));",
      "accumulated / neighbourCount",
    ] {
      #expect(shader.contains(token), "missing shader token: \(token)")
    }
    let executor = try String(
      contentsOf: root.appendingPathComponent("Sources/VoxeliaMetal/MetalVolumeExecutor.swift"),
      encoding: .utf8
    )
    for token in [
      "SIMD4(columns, rows, sampleCount, reconstructionRadius)",
      "exactly: request.quality.presentationReconstructionRadius",
    ] {
      #expect(executor.contains(token), "missing executor token: \(token)")
    }
    // Both the transient and the resident preparation paths pack the radius.
    let packingSites = executor.components(
      separatedBy: "exactly: request.quality.presentationReconstructionRadius"
    ).count - 1
    #expect(packingSites == 2, "packing sites: \(packingSites)")
  }

  // MARK: - GPU witness

  @Test("the staged presentation fragment reproduces the box average and passes radius zero unchanged")
  func presentationFragmentWitness() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let columns = 24
    let rows = 16
    // Deterministic pseudo-random raster (linear congruential); no imaging
    // material.
    var state: UInt32 = 0x2468_ACE1
    var pixels = [SIMD4<Float>]()
    pixels.reserveCapacity(columns * rows)
    for _ in 0..<(columns * rows) {
      var channels = [Float]()
      for _ in 0..<4 {
        state = state &* 1_664_525 &+ 1_013_904_223
        channels.append(Float(state >> 8) / Float(1 << 24))
      }
      pixels.append(SIMD4(channels[0], channels[1], channels[2], channels[3]))
    }
    let harness = try FragmentHarness(device: device)
    let identity = try harness.present(pixels: pixels, columns: columns, rows: rows, radius: 0)
    // The fragment returns half precision: one part in a thousand.
    let halfRounding: Float = 0.001
    let identityError = Self.maximumError(identity, pixels)
    #expect(identityError <= halfRounding, "radius zero must pass through: \(identityError)")
    let identitySpread = Self.spread(identity)
    for radius in 1...2 {
      let presented = try harness.present(
        pixels: pixels, columns: columns, rows: rows, radius: UInt32(radius)
      )
      let expected = Self.boxAverage(pixels, columns: columns, rows: rows, radius: radius)
      let error = Self.maximumError(presented, expected)
      #expect(error <= 2 * halfRounding, "radius \(radius) maximum error: \(error)")
      let spread = Self.spread(presented)
      #expect(spread < identitySpread / 2, "radius \(radius) spread \(spread) vs \(identitySpread)")
      let meanShift = abs(Self.mean(presented) - Self.mean(identity))
      #expect(meanShift < 0.02, "radius \(radius) mean shift \(meanShift)")
    }
  }

  // MARK: - Helpers

  private static func commitment(radius: Int? = nil) throws -> RenderQualityCommitment {
    if let radius {
      return try RenderQualityCommitment(
        sampleStepLength: 0.5,
        referenceSampleLength: 0.5,
        maximumPixelCount: 64,
        maximumSamplesPerRay: 64,
        maximumTotalSamples: 4_096,
        presentationReconstructionRadius: radius
      )
    }
    return try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 64,
      maximumSamplesPerRay: 64,
      maximumTotalSamples: 4_096
    )
  }

  private static func boxAverage(
    _ pixels: [SIMD4<Float>], columns: Int, rows: Int, radius: Int
  ) -> [SIMD4<Float>] {
    var output = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: pixels.count)
    let neighbourCount = Float((2 * radius + 1) * (2 * radius + 1))
    for row in 0..<rows {
      for column in 0..<columns {
        var accumulated = SIMD4<Float>(repeating: 0)
        for rowOffset in -radius...radius {
          let sampleRow = min(max(row + rowOffset, 0), rows - 1)
          for columnOffset in -radius...radius {
            let sampleColumn = min(max(column + columnOffset, 0), columns - 1)
            accumulated += pixels[sampleColumn + sampleRow * columns]
          }
        }
        output[column + row * columns] = accumulated / neighbourCount
      }
    }
    return output
  }

  private static func maximumError(_ observed: [SIMD4<Float>], _ expected: [SIMD4<Float>]) -> Float {
    var maximum: Float = 0
    for index in observed.indices {
      for lane in 0..<4 {
        maximum = max(maximum, abs(observed[index][lane] - expected[index][lane]))
      }
    }
    return maximum
  }

  private static func mean(_ pixels: [SIMD4<Float>]) -> Float {
    var total: Float = 0
    for pixel in pixels { total += pixel.x + pixel.y + pixel.z + pixel.w }
    return total / Float(pixels.count * 4)
  }

  /// Mean absolute deviation of every channel from the raster mean.
  private static func spread(_ pixels: [SIMD4<Float>]) -> Float {
    let average = mean(pixels)
    var total: Float = 0
    for pixel in pixels {
      total += abs(pixel.x - average) + abs(pixel.y - average)
        + abs(pixel.z - average) + abs(pixel.w - average)
    }
    return total / Float(pixels.count * 4)
  }

  private struct Fixture {
    let scene: RenderScene
    let viewport: RenderViewport

    static func make() throws -> Fixture {
      let values = (0..<(8 * 8 * 8)).map { UInt8(truncatingIfNeeded: $0) }
      let volume = try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
      let scene = try RenderScene(
        volume: volume,
        camera: ParallelRenderCamera(
          nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
          columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
          rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
          viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
          columnSpacing: 1,
          rowSpacing: 1,
          depth: 8
        ),
        transferFunction: RenderTransferFunction(controlPoints: [
          RenderTransferControlPoint(
            scalar: 0,
            value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
          ),
          RenderTransferControlPoint(
            scalar: 255,
            value: RenderLinearRGBA(red: 0.8, green: 0.4, blue: 0.2, opacity: 0.9)
          ),
        ]),
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      )
      return Fixture(scene: scene, viewport: try RenderViewport(columns: 8, rows: 8))
    }
  }

  /// Drives the staged presentation vertex and fragment entry points into an
  /// offscreen float raster so the reconstruction can be read back exactly.
  private struct FragmentHarness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    init(device: any MTLDevice) throws {
      self.device = device
      let artifact = try MetalShaderAuthority.stagedArtifact()
      let data = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
      let library = try device.makeLibrary(data: data)
      guard
        let vertex = library.makeFunction(
          name: MetalShaderAuthority.presentationVertexEntryPoint
        ),
        let fragment = library.makeFunction(
          name: MetalShaderAuthority.presentationFragmentEntryPoint
        ),
        let queue = device.makeCommandQueue()
      else {
        throw MetalContractError.presentationPipelineUnavailable
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertex
      descriptor.fragmentFunction = fragment
      descriptor.colorAttachments[0].pixelFormat = .rgba32Float
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
      self.queue = queue
    }

    func present(
      pixels: [SIMD4<Float>], columns: Int, rows: Int, radius: UInt32
    ) throws -> [SIMD4<Float>] {
      let counts = [
        SIMD4<UInt32>(0, 0, 0, 0),
        SIMD4<UInt32>(UInt32(columns), UInt32(rows), 1, radius),
      ]
      let pixelBuffer = try makeBuffer(pixels)
      let countBuffer = try makeBuffer(counts)
      let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba32Float, width: columns, height: rows, mipmapped: false
      )
      textureDescriptor.usage = [.renderTarget]
      textureDescriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
        throw MetalContractError.resourceAllocationFailed
      }
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = texture
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .store
      guard let commandBuffer = queue.makeCommandBuffer(),
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
      else {
        throw MetalContractError.presentationCommandEncodingFailed
      }
      encoder.setRenderPipelineState(pipeline)
      encoder.setFragmentBuffer(pixelBuffer, offset: 0, index: 0)
      encoder.setFragmentBuffer(countBuffer, offset: 0, index: 1)
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      encoder.endEncoding()
      commandBuffer.commit()
      commandBuffer.waitUntilCompleted()
      guard commandBuffer.status == .completed else {
        throw MetalContractError.commandExecutionFailed
      }
      var output = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: columns * rows)
      let bytesPerRow = columns * MemoryLayout<SIMD4<Float>>.stride
      unsafe output.withUnsafeMutableBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe texture.getBytes(
          base,
          bytesPerRow: bytesPerRow,
          from: MTLRegionMake2D(0, 0, columns, rows),
          mipmapLevel: 0
        )
      }
      return output
    }

    private func makeBuffer<Element>(_ values: [Element]) throws -> any MTLBuffer {
      let byteCount = values.count * MemoryLayout<Element>.stride
      guard let buffer = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
        throw MetalContractError.resourceAllocationFailed
      }
      unsafe values.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe buffer.contents().copyMemory(from: base, byteCount: bytes.count)
      }
      return buffer
    }
  }
}
