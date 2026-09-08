// SPDX-License-Identifier: MIT

import Foundation
@unsafe @preconcurrency import Metal
import Testing
@testable import VoxeliaMetal

@Suite("Display quantization and exact opaque-ray completion", .serialized)
struct DisplayQuantizationAndOpaqueRayTests {
  @Test("smooth display levels retain fractional-code means without wide quantization bands")
  func fractionalDisplayLevels() throws {
    let harness = try Harness()
    for code in [0.0, 0.125, 1.375, 10.625, 63.25, 127.5, 193.75, 254.875, 255.0] {
      let linear = Self.decode(code / 255)
      let pixels = [SIMD4<Float>](repeating: SIMD4(linear, linear, linear, 1), count: 64)
      let result = try harness.present(pixels, width: 8, height: 8)
      let red = stride(from: 2, to: result.bytes.count, by: 4).map { Double(result.bytes[$0]) }
      let mean = red.reduce(0, +) / 64
      #expect(abs(mean - code) <= 1.0 / 64, "code \(code), mean \(mean)")
      #expect(red.allSatisfy { abs($0 - code) < 1 || code == 0 || code == 255 })
      for offset in stride(from: 0, to: result.bytes.count, by: 4) {
        #expect(result.bytes[offset] == result.bytes[offset + 1])
        #expect(result.bytes[offset + 1] == result.bytes[offset + 2])
        #expect(result.bytes[offset + 3] == 255)
      }
      if code == 0 || code == 255 { #expect(red.allSatisfy { $0 == code }) }
    }
  }

  @Test("display rounding is stable across frames and never enters retained history")
  func temporalAndHistoryIsolation() throws {
    let harness = try Harness()
    let pixels = (0..<256).map { index in
      let value = Float(index) / 512
      return SIMD4<Float>(value, value / 2, value / 4, 0.75)
    }
    let first = try harness.present(pixels, width: 16, height: 16, writeHistory: true)
    let second = try harness.present(pixels, width: 16, height: 16, writeHistory: true)
    #expect(first.bytes == second.bytes)
    #expect(first.history == pixels)
    #expect(second.history == pixels)
    let transparent = try harness.present([.zero], width: 1, height: 1)
    #expect(transparent.bytes == [0, 0, 0, 0])
    let endpoint = try harness.present([SIMD4(1, 0, 1, 1)], width: 1, height: 1)
    #expect(endpoint.bytes == [255, 0, 255, 255])
  }

  @Test("unit opacity excludes rear colours while nearly opaque rays retain every contribution")
  func exactOpaqueCompletion() throws {
    let harness = try Harness()
    for opacity: Float in [0, 0.0001, 0.05, 0.5, 0.999, 1] {
      let observed = try harness.march(opacity: opacity)
      var expected = SIMD4<Float>.zero
      for index in 0..<128 {
        let color: SIMD3<Float> = index < 64 ? SIMD3(0.75, 0.25, 0.125) : SIMD3(0.125, 0.25, 0.75)
        let weight = (1 - expected.w) * opacity
        expected.x += weight * color.x
        expected.y += weight * color.y
        expected.z += weight * color.z
        expected.w += weight
      }
      for component in 0..<4 {
        #expect(abs(observed[component] - expected[component]) < 0.000003,
                "opacity \(opacity), component \(component)")
      }
      if opacity == 1 { #expect(observed == SIMD4(0.75, 0.25, 0.125, 1)) }
    }
  }

  private static func decode(_ encoded: Double) -> Float {
    Float(encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4))
  }

  @Test("interior gradient reuse matches polynomial derivatives at every supported stencil")
  func interiorGradientOracle() throws {
    let harness = try Harness()
    let spacing = SIMD3<Float>(0.5, 1.25, 2)
    for radius: Float in [1, 2, 3, 4] {
      for point in [SIMD3<Float>(8, 8, 8), SIMD3(8.125, 9.375, 10.625)] {
        // f = 5x² + 2y² + z² + 3xy. Its central differences are linear
        // for every radius; trilinear interpolation reproduces them exactly.
        let gradient = SIMD3<Float>(10 * point.x + 3 * point.y,
                                    4 * point.y + 3 * point.x, 2 * point.z) / spacing
        let magnitude = (gradient.x * gradient.x + gradient.y * gradient.y + gradient.z * gradient.z).squareRoot()
        let diffuse = gradient.z / magnitude
        let highlight = 0.14 * pow(diffuse, 24)
        let expected = SIMD4<Float>(0.8 * (0.22 + 0.72 * diffuse) + highlight,
                                    0.6 * (0.22 + 0.72 * diffuse) + highlight,
                                    0.4 * (0.22 + 0.72 * diffuse) + highlight, 1)
        let observed = try harness.gradient(point: point, radius: radius, spacing: spacing)
        for component in 0..<4 { #expect(abs(observed[component] - expected[component]) < 0.000003) }
        let excluded = try harness.gradient(point: point, radius: radius, spacing: spacing, exclusion: 1)
        #expect(excluded == SIMD4(0.8, 0.6, 0.4, 1))
        if point == SIMD3(8, 8, 8) {
          let zeroWeight = try harness.gradient(point: point, radius: radius, spacing: spacing, exclusion: 2)
          #expect(zeroWeight == observed)
        }
      }
    }
  }

  private struct Harness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let presentation: any MTLRenderPipelineState
    let raycast: any MTLComputePipelineState

    init() throws {
      guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw MetalContractError.deviceUnavailable
      }
      let artifact = try MetalShaderAuthority.stagedArtifact()
      let bytes = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
      let library = try device.makeLibrary(data: bytes)
      guard let vertex = library.makeFunction(name: MetalShaderAuthority.presentationVertexEntryPoint),
            let kernel = library.makeFunction(name: MetalShaderAuthority.requiredEntryPoint) else {
        throw MetalContractError.shaderEntryPointMissing
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertex
      // The same factory used by the production executor, not a test-only selector.
      descriptor.fragmentFunction = try MetalPresentationQuantization.fragment(in: library)
      descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
      presentation = try device.makeRenderPipelineState(descriptor: descriptor)
      raycast = try device.makeComputePipelineState(function: kernel)
      self.device = device
      self.queue = queue
    }

    func present(
      _ pixels: [SIMD4<Float>], width: Int, height: Int, writeHistory: Bool = false
    ) throws -> (bytes: [UInt8], history: [SIMD4<Float>]) {
      let input = try buffer(pixels)
      let counts = try buffer([SIMD4<UInt32>.zero,
                               SIMD4(UInt32(width), UInt32(height), 1, 0),
                               SIMD4(UInt32(width), UInt32(height), writeHistory ? 1 : 0, 0)])
      let vectors = try buffer([SIMD4<Float>](repeating: .zero, count: 10))
      let history = try buffer([SIMD4<Float>](repeating: .zero, count: pixels.count))
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
      )
      descriptor.usage = .renderTarget
      descriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw MetalContractError.resourceAllocationFailed
      }
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = texture
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .store
      guard let command = queue.makeCommandBuffer(),
            let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setRenderPipelineState(presentation)
      for (index, value) in [input, counts, vectors, history].enumerated() {
        encoder.setFragmentBuffer(value, offset: 0, index: index)
      }
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
      var result = [UInt8](repeating: 0, count: pixels.count * 4)
      unsafe result.withUnsafeMutableBytes { output in
        unsafe texture.getBytes(output.baseAddress!, bytesPerRow: width * 4,
                                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
      }
      let pointer = unsafe history.contents().bindMemory(to: SIMD4<Float>.self, capacity: pixels.count)
      let retained = unsafe Array(UnsafeBufferPointer(start: pointer, count: pixels.count))
      return (result, retained)
    }

    func march(opacity: Float) throws -> SIMD4<Float> {
      // Samples lie at voxel centres: first half red, second half blue.
      let values = (0..<128).flatMap { z in [Float](repeating: z < 64 ? 0 : 1, count: 4) }
      let samples = try buffer(values)
      let controls = try buffer([SIMD4<Float>(0, 0, 0, 0), SIMD4(0.75, 0.25, 0.125, opacity),
                                 SIMD4(1, 0, 0, 0), SIMD4(0.125, 0.25, 0.75, opacity)])
      let vectors = try buffer([
        SIMD4<Float>.zero, SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1), SIMD4(0, 0, 1, 1),
        SIMD4(0.5, 0.5, -0.5, 0), SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1),
        SIMD4(0, 0, 1, 128), SIMD4(1, 1, 0, 0), SIMD4(0, 1, 0, 0)
      ])
      let counts = try buffer([SIMD4<UInt32>(2, 2, 128, 2), SIMD4(1, 1, 128, 0), .zero])
      let output = try buffer([SIMD4<Float>.zero])
      guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(raycast)
      for (index, value) in [samples, controls, vectors, counts, output, counts].enumerated() {
        encoder.setBuffer(value, offset: 0, index: index)
      }
      encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
      return unsafe output.contents().load(as: SIMD4<Float>.self)
    }

    private func buffer<T>(_ values: [T]) throws -> any MTLBuffer {
      let result = unsafe values.withUnsafeBytes { bytes in
        unsafe device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
      }
      guard let result else { throw MetalContractError.resourceAllocationFailed }
      return result
    }

    func gradient(point: SIMD3<Float>, radius: Float, spacing: SIMD3<Float>, exclusion: Int = 0) throws -> SIMD4<Float> {
      var values = [Float]()
      for z in 0..<32 {
        for y in 0..<32 {
          for x in 0..<32 { values.append(Float(5 * x * x + 2 * y * y + z * z + 3 * x * y)) }
        }
      }
      if exclusion != 0 {
        let x = Int(point.x) - Int(radius)
        let y = Int(point.y) + (exclusion == 2 ? 1 : 0)
        values[x + y * 32 + Int(point.z) * 1024] = Float(bitPattern: 0x7FC0_05ED)
      }
      let samples = try buffer(values)
      let controls = try buffer([SIMD4<Float>(0, 0, 0, 0), SIMD4(0.8, 0.6, 0.4, 1),
                                 SIMD4(20_000, 0, 0, 0), SIMD4(0.8, 0.6, 0.4, 1)])
      let origin = point * spacing - SIMD3<Float>(0, 0, 0.5)
      let vectors = try buffer([
        SIMD4<Float>.zero, SIMD4(1, 0, 0, spacing.x), SIMD4(0, 1, 0, spacing.y), SIMD4(0, 0, 1, spacing.z),
        SIMD4(origin.x, origin.y, origin.z, 0), SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1),
        SIMD4(0, 0, 1, 1), SIMD4(1, 1, 1, exclusion == 0 ? 0 : 1), SIMD4(0, radius, 0, 0)
      ])
      let counts = try buffer([SIMD4<UInt32>(32, 32, 32, 2), SIMD4(1, 1, 1, 0), .zero])
      let output = try buffer([SIMD4<Float>.zero])
      guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(raycast)
      for (index, value) in [samples, controls, vectors, counts, output, counts].enumerated() {
        encoder.setBuffer(value, offset: 0, index: index)
      }
      encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
      return unsafe output.contents().load(as: SIMD4<Float>.self)
    }
  }
}
