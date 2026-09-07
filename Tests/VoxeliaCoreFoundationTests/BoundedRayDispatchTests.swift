// SPDX-License-Identifier: MIT

import Foundation
import Testing
@unsafe @preconcurrency import Metal
import simd
@testable import VoxeliaMetal

@Suite("Bounded ray dispatch", .serialized)
struct BoundedRayDispatchTests {
  @Test("bounded groups cover arbitrary edge tiles within pipeline limits")
  func dispatchCoverage() {
    for columns in [1, 2, 31, 32, 33, 97] {
      for rows in [1, 3, 4, 17, 65] {
        for executionWidth in [16, 32, 64] {
          for maximum in [16, 64, 128, 256, 1024] {
            let group = MetalVolumeExecutor.rayThreadgroup(
              executionWidth: executionWidth, maximumThreads: maximum, columns: columns, rows: rows
            )
            #expect(group.columns > 0 && group.rows > 0)
            #expect(group.columns <= min(8, columns) && group.rows <= rows)
            #expect(group.columns * group.rows <= min(64, maximum))
            var visits = [Int](repeating: 0, count: columns * rows)
            for originY in stride(from: 0, to: rows, by: group.rows) {
              for originX in stride(from: 0, to: columns, by: group.columns) {
                for y in originY..<min(rows, originY + group.rows) {
                  for x in originX..<min(columns, originX + group.columns) { visits[y * columns + x] += 1 }
                }
              }
            }
            #expect(visits.allSatisfy { $0 == 1 })
          }
        }
      }
    }
  }

  @Test("staged multi-sample rays are bit-identical under bounded and maximum-sized groups")
  func physicalPixelEquivalence() throws {
    let harness = try Harness()
    let excluded = Float(bitPattern: 0x7FC0_05ED)
    for withExclusion in [false, true] {
      var values = [Float]()
      for z in 0..<24 {
        for y in 0..<24 {
          for x in 0..<24 {
            let scalar = Float((x * 317 + y * 97 + z * 43) % 2500)
            values.append(withExclusion && (x + 2 * y + z) % 13 == 0 ? excluded : scalar)
          }
        }
      }
      let samples = try harness.buffer(values)
      for raster in [1, 31, 33, 65] {
        for angle: Float in [0, 0.173, -0.247] {
          let view = SIMD3<Float>(sin(angle), 0, cos(angle))
          let camera = Camera(origin: SIMD3(-2.17, -1.31, -3.23),
                              column: SIMD3(cos(angle), 0, -sin(angle)), row: SIMD3(0, 1, 0),
                              view: view, pixel: 28 / Float(raster), depth: 31)
          for lit in [false, true] {
            let bounded = try harness.march(samples: samples, dimensions: 24, raster: raster,
                                            spacing: 1, camera: camera, lit: lit)
            let control = try harness.march(samples: samples, dimensions: 24, raster: raster,
                                            spacing: 1, camera: camera, lit: lit, bounded: false)
            if raster > 1 { #expect(control.contains { $0.w > 0 }) }
            for (first, second) in zip(bounded, control) {
              #expect((0..<4).allSatisfy { first[$0].isFinite && first[$0].bitPattern == second[$0].bitPattern })
            }
          }
        }
      }
    }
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

    init() throws {
      guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw MetalContractError.commandEncodingFailed
      }
      let artifact = try MetalShaderAuthority.stagedArtifact()
      let data = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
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
      camera: Camera, lit: Bool, material: [SIMD4<Float>]? = nil, bounded: Bool = true
    ) throws -> [SIMD4<Float>] {
      let controls = try buffer(material ?? [SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2),
                                            SIMD4<Float>(3_000, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2)])
      let vectors = try buffer([
        SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(1, 0, 0, spacing), SIMD4<Float>(0, 1, 0, spacing), SIMD4<Float>(0, 0, 1, spacing),
        SIMD4<Float>(camera.origin, 0), SIMD4<Float>(camera.column, camera.pixel), SIMD4<Float>(camera.row, camera.pixel),
        SIMD4<Float>(camera.view, camera.depth), SIMD4<Float>(0.47, 0.5, lit ? 1 : 0, 1), SIMD4<Float>(0, 1, 0, 0)
      ])
      let counts = try buffer([SIMD4<UInt32>(dimensions, dimensions, dimensions, 2),
                               SIMD4<UInt32>(UInt32(raster), UInt32(raster), UInt32(ceil(camera.depth / 0.47)), 0), SIMD4<UInt32>.zero])
      let output = try buffer([SIMD4<Float>](repeating: .zero, count: raster * raster))
      guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(pipeline)
      for (index, buffer) in [samples, controls, vectors, counts, output, counts].enumerated() {
        encoder.setBuffer(buffer, offset: 0, index: index)
      }
      let width = min(raster, pipeline.threadExecutionWidth)
      let group = MetalVolumeExecutor.rayThreadgroup(
        executionWidth: pipeline.threadExecutionWidth,
        maximumThreads: pipeline.maxTotalThreadsPerThreadgroup, columns: raster, rows: raster
      )
      let shape = bounded
        ? MTLSize(width: group.columns, height: group.rows, depth: 1)
        : MTLSize(width: width, height: min(raster, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1)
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
