// SPDX-License-Identifier: MIT

#if os(macOS) && arch(arm64)
import CryptoKit
import Foundation
import Testing
@unsafe @preconcurrency import Metal
import simd
@testable import VoxeliaMetal

@Suite("Conservative empty-ray culling", .serialized)
struct EmptyRayCullingTests {
  @Test("staged culling preserves synthetic lit and unlit motion at several scales")
  func stagedMotionEquivalence() throws {
    let candidate = try Harness()
    let reference = try Harness(reference: true)
    for exclusion in [false, true] {
      let values: [Float] = (0..<13_824).map { index in
        let x = index % 24, y = index / 24 % 24, z = index / 576
        return exclusion && (x + 2 * y + z) % 13 == 0
          ? Float(bitPattern: 0x7FC0_05ED) : Float((x * 317 + y * 97 + z * 43) % 2_500)
      }
      let samples = try candidate.buffer(values)
      for scale: Float in [0.25, 1, 4] {
        for zoom: Float in [0.75, 1, 1.5, 2] {
          for angle: Float in [0, 0.173, -0.247] {
            let view = SIMD3<Float>(sin(angle), 0, cos(angle))
            let camera = Camera(origin: SIMD3(-12.17, -12.31, -3.23) * scale,
              column: SIMD3(cos(angle), 0, -sin(angle)), row: SIMD3(0, 1, 0), view: view,
              pixel: 48 * scale / (33 * zoom), depth: 42 * scale)
            for lit in [false, true] {
              let first = try candidate.march(samples: samples, dimensions: 24, raster: 33,
                spacing: scale, camera: camera, lit: lit)
              let second = try reference.march(samples: samples, dimensions: 24, raster: 33,
                spacing: scale, camera: camera, lit: lit)
              #expect(second.contains { $0.w > 0 })
              Self.expectEquivalent(first, second)
            }
          }
        }
      }
    }
  }

  @Test("half-voxel faces, reverse rays, extreme units and translated frames remain conservative")
  func boundaryAndScaleEquivalence() throws {
    let candidate = try Harness()
    let reference = try Harness(reference: true)
    let samples = try candidate.buffer([Float](repeating: 700, count: 512))
    let tilt = simd_quatf(angle: 0.317, axis: simd_normalize(SIMD3<Float>(1, 2, 3)))
    let identity = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)]
    for axes in [identity, identity.map { tilt.act($0) }] {
      for scale: Float in [1e-30, 1e-12, 1, 1e12, 1e30] {
        for translation: Float in [0, 10_000] {
          let origin = SIMD3<Float>(translation, -translation, translation) * scale
          for face: Float in [-0.501, -0.5, -0.499, 7.499, 7.5, 7.501] {
            for sign: Float in [-1, 1] {
              let local = SIMD3<Float>(face, 3.13, sign > 0 ? -2 : 10)
              let start = origin + (axes[0] * local.x + axes[1] * local.y + axes[2] * local.z) * scale
              let camera = Camera(origin: start, column: axes[0], row: axes[1], view: axes[2] * sign,
                pixel: 0, depth: 12 * scale)
              let first = try candidate.march(samples: samples, dimensions: 8, raster: 1,
                spacing: scale, camera: camera, lit: false, origin: origin, axes: axes)
              let second = try reference.march(samples: samples, dimensions: 8, raster: 1,
                spacing: scale, camera: camera, lit: false, origin: origin, axes: axes)
              Self.expectEquivalent(first, second)
            }
          }
        }
      }
    }
  }

  private static func expectEquivalent(_ first: [SIMD4<Float>], _ second: [SIMD4<Float>]) {
    #expect(first.count == second.count)
    let equal = zip(first, second).allSatisfy { a, b in
      (0..<4).allSatisfy { a[$0].isFinite && a[$0].bitPattern == b[$0].bitPattern }
    }
    #expect(equal)
  }

  private struct Camera {
    let origin: SIMD3<Float>
    let column: SIMD3<Float>
    let row: SIMD3<Float>
    let view: SIMD3<Float>
    let pixel: Float
    let depth: Float
  }

  /// Loads the governed staged artifact, never a runtime-compiled substitute.
  private struct Harness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLComputePipelineState

    init(reference: Bool = false) throws {
      guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw MetalContractError.commandEncodingFailed
      }
      let bytes: [UInt8]
      if reference {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("TestSupport/EmptyRayReference-macos.metallib"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "584b235ef18d8f81ba2590bda65ec775d6398d46432dda2f3761c2651ffa88a3")
        bytes = Array(data)
      } else {
        bytes = try MetalShaderAuthority.stagedArtifact().bytes
      }
      let data = unsafe bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
      let library = try device.makeLibrary(data: data)
      guard let function = library.makeFunction(name: MetalShaderAuthority.requiredEntryPoint) else {
        throw MetalContractError.shaderEntryPointMissing
      }
      pipeline = try device.makeComputePipelineState(function: function)
      self.device = device
      self.queue = queue
    }

    func march(
      samples: any MTLBuffer, dimensions: UInt32 = 68, raster: Int = 96, spacing: Float = 0.9,
      camera: Camera, lit: Bool, material: [SIMD4<Float>]? = nil,
      origin: SIMD3<Float> = .zero, axes: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
    ) throws -> [SIMD4<Float>] {
      let controls = try buffer(material ?? [SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2),
                                            SIMD4<Float>(3_000, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2)])
      let vectors = try buffer([
        SIMD4<Float>(origin, 0), SIMD4<Float>(axes[0], spacing), SIMD4<Float>(axes[1], spacing), SIMD4<Float>(axes[2], spacing),
        SIMD4<Float>(camera.origin, 0), SIMD4<Float>(camera.column, camera.pixel), SIMD4<Float>(camera.row, camera.pixel),
        SIMD4<Float>(camera.view, camera.depth), SIMD4<Float>(spacing * 0.47, spacing * 0.5, lit ? 1 : 0, 1), SIMD4<Float>(0, 1, 0, 0)
      ])
      let counts = try buffer([SIMD4<UInt32>(dimensions, dimensions, dimensions, 2),
                               SIMD4<UInt32>(UInt32(raster), UInt32(raster), UInt32(ceil(camera.depth / (spacing * 0.47))), 0), SIMD4<UInt32>.zero])
      let output = try buffer([SIMD4<Float>](repeating: .zero, count: raster * raster))
      guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(pipeline)
      for (index, buffer) in [samples, controls, vectors, counts, output, counts].enumerated() {
        encoder.setBuffer(buffer, offset: 0, index: index)
      }
      let width = min(raster, pipeline.threadExecutionWidth)
      let shape = MTLSize(width: width, height: min(raster, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1)
      encoder.dispatchThreads(MTLSize(width: raster, height: raster, depth: 1),
                              threadsPerThreadgroup: shape)
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
      let pointer = unsafe output.contents().bindMemory(to: SIMD4<Float>.self, capacity: raster * raster)
      return unsafe Array(UnsafeBufferPointer(start: pointer, count: raster * raster))
    }

    func buffer<T>(_ values: [T]) throws -> any MTLBuffer {
      let count = values.count * MemoryLayout<T>.stride
      guard let buffer = device.makeBuffer(length: count, options: .storageModeShared) else {
        throw MetalContractError.resourceAllocationFailed
      }
      unsafe values.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe buffer.contents().copyMemory(from: base, byteCount: count)
      }
      return buffer
    }
  }
}

#endif
