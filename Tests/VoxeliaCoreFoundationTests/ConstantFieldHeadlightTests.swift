// SPDX-License-Identifier: MIT

import Foundation
import Testing
@unsafe @preconcurrency import Metal
import simd
@testable import VoxeliaMetal

/// Physical witnesses of constant reconstruction, independently generated
/// scalars only. A flat field has no normal and must retain its material colour
/// while its sampling lattice moves; a real gradient must still be shaded.
@Suite("Constant-field physical headlight", .serialized)
struct ConstantFieldHeadlightTests {
  @Test("a constant field never acquires changing hard-headlight shading during pan, zoom or orbit")
  func flatFieldMotionInvariant() throws {
    let harness = try Harness()
    let samples = try harness.buffer([Float](repeating: 1_500, count: 68 * 68 * 68))
    for family in ["pan", "zoom", "orbit"] {
      var prior: [SIMD4<Float>]?
      var materialDifference: Float = 0
      var motionDifference: Float = 0
      for phase in 0..<12 {
        let camera = Self.movingCamera(family: family, phase: phase)
        let unlit = try harness.march(samples: samples, camera: camera, lit: false)
        let lit = try harness.march(samples: samples, camera: camera, lit: true)
        materialDifference = max(materialDifference, Self.difference(lit, unlit))
        if let prior { motionDifference = max(motionDifference, Self.difference(lit, prior)) }
        prior = lit
      }
      #expect(materialDifference == 0, "\(family): false constant-field shade \(materialDifference)")
      #expect(motionDifference == 0, "\(family): changing constant-field shade \(motionDifference)")
    }
  }

  @Test("equal included contributors retain exact scalar and independent coverage at exclusion and support edges")
  func constantIncludedSupport() throws {
    let harness = try Harness()
    let excluded = Float(bitPattern: 0x7FC0_05ED)
    let point = SIMD3<Float>(0.25, 0.25, 0.25)
    // First included corner can occur anywhere; empty support stays empty.
    for point in [point, SIMD3<Float>(0.2137, 0.07631, 0.27313)] {
      for mask in [0xFF, 0xFE, 0xAA, 0x80, 0x00] {
        let samples = (0..<8).map { mask & (1 << $0) != 0 ? Float(1_500) : excluded }
        let coverage = (0..<8).reduce(0.0) { total, corner in
          guard mask & (1 << corner) != 0 else { return total }
          let x = corner & 1 != 0 ? Double(point.x) : 1 - Double(point.x)
          let y = corner & 2 != 0 ? Double(point.y) : 1 - Double(point.y)
          let z = corner & 4 != 0 ? Double(point.z) : 1 - Double(point.z)
          return total + x * y * z
        }
        let observed = try harness.sample(samples, at: point, material: Self.narrowMaterial)
        let expected = SIMD4<Float>(0.5, 0.5, 0.5, 1) * Float(coverage)
        #expect(Self.maximumComponent(observed - expected) < 0.000002, "support mask \(mask), point \(point)")
      }
    }
    // Zero-weight corners cannot affect scalar equality, exclusion or coverage.
    for unused in [excluded, -Float.greatestFiniteMagnitude] {
      let samples = [Float(1_500)] + [Float](repeating: unused, count: 7)
      let observed = try harness.sample(samples, at: .zero, material: Self.narrowMaterial)
      #expect(observed == SIMD4<Float>(0.5, 0.5, 0.5, 1))
    }
    let samples = [Float](repeating: 1_500, count: 8)
    for point in [SIMD3<Float>(-0.5, 0.5, 0.5), SIMD3<Float>(1.5, 0.5, 0.5)] {
      let observed = try harness.sample(samples, at: point, material: Self.narrowMaterial)
      #expect(observed == SIMD4<Float>(0.5, 0.5, 0.5, 1))
    }
    let outside = try harness.sample(samples, at: SIMD3<Float>(-0.5001, 0.5, 0.5), material: Self.narrowMaterial)
    #expect(outside == .zero)
    // Equality is numerical: either sign of zero denotes the same scalar.
    // This witness claims equal rendering, not preservation of its sign bit.
    let zeroMaterial = [SIMD4<Float>(-1, 0, 0, 0), SIMD4<Float>(0, 0, 0, 1),
                        SIMD4<Float>(1, 0, 0, 0), SIMD4<Float>(1, 1, 1, 1)]
    for first: Float in [0.0, -0.0] {
      let mixedZero = [first, -first, first, -first, first, -first, first, -first]
      let observed = try harness.sample(mixedZero, at: point, material: zeroMaterial)
      #expect(observed == SIMD4<Float>(0.5, 0.5, 0.5, 1))
    }
  }

  @Test("finite positive, negative, fractional and extreme constants remain finite with partial support")
  func finiteConstantExtrema() throws {
    let harness = try Harness()
    let excluded = Float(bitPattern: 0x7FC0_05ED)
    for value: Float in [0, 0.1, -0.1, 1_500, .greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
      let material = [SIMD4<Float>(-.greatestFiniteMagnitude, 0, 0, 0), SIMD4<Float>(0.5, 0.25, 0.75, 1),
                      SIMD4<Float>(.greatestFiniteMagnitude, 0, 0, 0), SIMD4<Float>(0.5, 0.25, 0.75, 1)]
      for withExclusion in [false, true] {
        var samples = [Float](repeating: value, count: 8)
        if withExclusion { samples[0] = excluded }
        let observed = try harness.sample(samples, at: SIMD3<Float>(0.25, 0.25, 0.25), material: material)
        let coverage: Float = withExclusion ? 0.578125 : 1
        let expected = SIMD4<Float>(0.5, 0.25, 0.75, 1) * coverage
        #expect((0..<4).allSatisfy { observed[$0].isFinite })
        #expect(Self.maximumComponent(observed - expected) < 0.000002)
      }
    }
  }

  @Test("a heterogeneous linear scalar ramp retains its independently calculated physical shading")
  func genuineRampShading() throws {
    let harness = try Harness()
    var values = [Float]()
    for z in 0..<16 {
      for y in 0..<16 {
        for x in 0..<16 { values.append(Float(100 * x + 20 * y + 2 * z)) }
      }
    }
    let camera = Camera(origin: SIMD3(3.13, 3.29, 5.26), column: SIMD3(1, 0, 0),
                        row: SIMD3(0, 1, 0), view: SIMD3(0, 0, 1), pixel: 0.5, depth: 1)
    let samples = try harness.buffer(values)
    let lit = try harness.march(samples: samples, dimensions: 16, raster: 8, spacing: 1, camera: camera, lit: true)
    let unlit = try harness.march(samples: samples, dimensions: 16, raster: 8, spacing: 1, camera: camera, lit: false)
    let magnitude = (10_000.0 + 400.0 + 4.0).squareRoot()
    let diffuse = Float(2.0 / magnitude)
    let gain = 0.22 + 0.72 * diffuse
    let highlight = 0.14 * pow(diffuse, 24)
    let expected = SIMD4<Float>((0.8 * gain + highlight) * 0.2,
                               (0.6 * gain + highlight) * 0.2,
                               (0.4 * gain + highlight) * 0.2, 0.2)
    #expect(lit.allSatisfy { Self.maximumComponent($0 - expected) < 0.00003 })
    #expect(Self.difference(lit, unlit) > 0.1)
  }

  private static let narrowMaterial = [SIMD4<Float>(1_499.999, 0, 0, 0), SIMD4<Float>(0, 0, 0, 1),
                                       SIMD4<Float>(1_500.001, 0, 0, 0), SIMD4<Float>(1, 1, 1, 1)]

  private struct Camera {
    let origin: SIMD3<Float>
    let column: SIMD3<Float>
    let row: SIMD3<Float>
    let view: SIMD3<Float>
    let pixel: Float
    let depth: Float
  }

  private static func movingCamera(family: String, phase: Int) -> Camera {
    let phase = Float(phase)
    let angle: Float = family == "orbit" ? phase * 0.001 : 0
    let view = SIMD3<Float>(sin(angle), 0, cos(angle))
    let column = SIMD3<Float>(cos(angle), 0, -sin(angle))
    let row = SIMD3<Float>(0, 1, 0)
    let pixel: Float = 0.47 / (family == "zoom" ? 1 + phase * 0.002 : 1)
    var center = SIMD3<Float>(31.2137, 32.07631, 31.27313) * 0.9
    if family == "pan" { center += SIMD3<Float>(phase * 0.013, phase * 0.007, 0) }
    let origin = center - column * (95 * pixel / 2) - row * (95 * pixel / 2) - view * 0.45
    return Camera(origin: origin, column: column, row: row, view: view, pixel: pixel, depth: 0.9)
  }

  private static func maximumComponent(_ value: SIMD4<Float>) -> Float {
    max(abs(value.x), abs(value.y), abs(value.z), abs(value.w))
  }

  private static func difference(_ first: [SIMD4<Float>], _ second: [SIMD4<Float>]) -> Float {
    zip(first, second).reduce(Float(0)) { max($0, maximumComponent($1.0 - $1.1)) }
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

    func sample(_ samples: [Float], at point: SIMD3<Float>, material: [SIMD4<Float>]) throws -> SIMD4<Float> {
      let camera = Camera(origin: point - SIMD3(0, 0, 0.5), column: SIMD3(1, 0, 0),
                          row: SIMD3(0, 1, 0), view: SIMD3(0, 0, 1), pixel: 1, depth: 1)
      return try march(samples: buffer(samples), dimensions: 2, raster: 1, spacing: 1,
                       camera: camera, lit: false, material: material)[0]
    }

    func march(
      samples: any MTLBuffer, dimensions: UInt32 = 68, raster: Int = 96, spacing: Float = 0.9,
      camera: Camera, lit: Bool, material: [SIMD4<Float>]? = nil
    ) throws -> [SIMD4<Float>] {
      let controls = try buffer(material ?? [SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2),
                                            SIMD4<Float>(3_000, 0, 0, 0), SIMD4<Float>(0.8, 0.6, 0.4, 0.2)])
      let vectors = try buffer([
        SIMD4<Float>(0, 0, 0, 0), SIMD4<Float>(1, 0, 0, spacing), SIMD4<Float>(0, 1, 0, spacing), SIMD4<Float>(0, 0, 1, spacing),
        SIMD4<Float>(camera.origin, 0), SIMD4<Float>(camera.column, camera.pixel), SIMD4<Float>(camera.row, camera.pixel),
        SIMD4<Float>(camera.view, camera.depth), SIMD4<Float>(camera.depth, camera.depth, lit ? 1 : 0, 0), SIMD4<Float>(0, 1, 0, 0)
      ])
      let counts = try buffer([SIMD4<UInt32>(dimensions, dimensions, dimensions, 2),
                               SIMD4<UInt32>(UInt32(raster), UInt32(raster), 1, 0), SIMD4<UInt32>.zero])
      let output = try buffer([SIMD4<Float>](repeating: .zero, count: raster * raster))
      guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(pipeline)
      for (index, buffer) in [samples, controls, vectors, counts, output, counts].enumerated() {
        encoder.setBuffer(buffer, offset: 0, index: index)
      }
      let width = min(raster, pipeline.threadExecutionWidth)
      encoder.dispatchThreads(MTLSize(width: raster, height: raster, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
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
