// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public struct MetalExecutionObservation: Sendable {
  public let result: RenderResult
  public let cpuEncodingDuration: RenderPolicyDuration
  public let gpuExecutionDuration: RenderPolicyDuration
  public let requestedResourceBytes: UInt64
  public let accountedResourceBytes: UInt64
  public let actualAllocatedBytes: UInt64
  public let shaderManifest: MetalShaderArtifactManifest
}

public actor MetalVolumeExecutor {
  private let device: any MTLDevice
  private let commandQueue: any MTLCommandQueue
  private let pipeline: any MTLComputePipelineState
  private let shaderManifest: MetalShaderArtifactManifest

  public init() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    guard let commandQueue = device.makeCommandQueue() else {
      throw MetalContractError.commandQueueUnavailable
    }
    let artifact = try MetalShaderAuthority.stagedArtifact()
    let library: any MTLLibrary
    do {
      library = try device.makeLibrary(data: unsafe Self.dispatchData(artifact.bytes))
    } catch {
      throw MetalContractError.shaderArtifactDigestMismatch
    }
    guard let function = library.makeFunction(name: MetalShaderAuthority.requiredEntryPoint) else {
      throw MetalContractError.shaderEntryPointMissing
    }
    do {
      pipeline = try device.makeComputePipelineState(function: function)
    } catch {
      throw MetalContractError.shaderEntryPointMissing
    }
    self.device = device
    self.commandQueue = commandQueue
    shaderManifest = artifact.manifest
  }

  public func execute(
    request: RenderRequest,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity
  ) async throws -> MetalExecutionObservation {
    try Task.checkCancellation()
    try validate(request)
    let prepared = try prepare(request)
    let requestedBytes = try modeledResourceBytes(for: prepared)
    let permit = try await ledger.reserve(
      reservationIdentity,
      requestedBytes: requestedBytes
    )
    do {
      let observation = try unsafe executePrepared(
        request: request,
        prepared: prepared,
        permit: permit
      )
      try await ledger.release(permit)
      return observation
    } catch {
      try? await ledger.release(permit)
      throw error
    }
  }

  private func validate(_ request: RenderRequest) throws {
    let dimensions = request.scene.volume.layout.dimensions
    guard dimensions.x >= 2, dimensions.y >= 2, dimensions.z >= 2 else {
      throw MetalContractError.unsupportedVolumeDimensions
    }
    guard request.outputProfile == .linearPremultipliedRGBA64 else {
      throw MetalContractError.unsupportedOutputProfile
    }
    guard request.outputIntent == .offscreenReadback
      || request.outputIntent == .presentationAndReadback
    else {
      throw MetalContractError.unsupportedOutputIntent
    }
  }

  private struct PreparedExecution {
    let samples: [Float]
    let controlRows: [SIMD4<Float>]
    let vectors: [SIMD4<Float>]
    let counts: [SIMD4<UInt32>]
    let outputByteCount: Int
  }

  private func prepare(_ request: RenderRequest) throws -> PreparedExecution {
    let volume = request.scene.volume
    let dimensions = volume.layout.dimensions
    var samples = [Float]()
    samples.reserveCapacity(dimensions.voxelCount)
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      for y in 0..<dimensions.y {
        for x in 0..<dimensions.x {
          samples.append(Float(try volume.calibratedValue(x: x, y: y, z: z)))
        }
      }
    }
    var controlRows = [SIMD4<Float>]()
    controlRows.reserveCapacity(request.scene.transferFunction.controlPoints.count * 2)
    for point in request.scene.transferFunction.controlPoints {
      controlRows.append(SIMD4(Float(point.scalar), 0, 0, 0))
      controlRows.append(
        SIMD4(
          Float(point.value.red),
          Float(point.value.green),
          Float(point.value.blue),
          Float(point.value.opacity)
        ))
    }
    let geometry = volume.geometry
    let camera = request.scene.camera
    let vectors: [SIMD4<Float>] = [
      point(geometry.frame.origin),
      vector(geometry.frame.xAxis, w: geometry.spacing.x),
      vector(geometry.frame.yAxis, w: geometry.spacing.y),
      vector(geometry.frame.zAxis, w: geometry.spacing.z),
      point(camera.nearPlaneOrigin),
      vector(camera.columnDirection, w: camera.columnSpacing),
      vector(camera.rowDirection, w: camera.rowSpacing),
      vector(camera.viewDirection, w: camera.depth),
      SIMD4(
        Float(request.quality.sampleStepLength),
        Float(request.quality.referenceSampleLength),
        0,
        0
      ),
    ]
    guard
      let x = UInt32(exactly: dimensions.x),
      let y = UInt32(exactly: dimensions.y),
      let z = UInt32(exactly: dimensions.z),
      let controls = UInt32(exactly: request.scene.transferFunction.controlPoints.count),
      let columns = UInt32(exactly: request.viewport.columns),
      let rows = UInt32(exactly: request.viewport.rows),
      let sampleCount = UInt32(exactly: request.samplesPerRay)
    else {
      throw MetalContractError.resourceSizeOverflow
    }
    let outputByteCount = try checkedByteCount(
      count: request.viewport.pixelCount,
      stride: MemoryLayout<SIMD4<Float>>.stride
    )
    return PreparedExecution(
      samples: samples,
      controlRows: controlRows,
      vectors: vectors,
      counts: [SIMD4(x, y, z, controls), SIMD4(columns, rows, sampleCount, 0)],
      outputByteCount: outputByteCount
    )
  }

  private func modeledResourceBytes(for prepared: PreparedExecution) throws -> UInt64 {
    let lengths = [
      try checkedByteCount(count: prepared.samples.count, stride: MemoryLayout<Float>.stride),
      try checkedByteCount(
        count: prepared.controlRows.count,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ),
      try checkedByteCount(
        count: prepared.vectors.count,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ),
      try checkedByteCount(
        count: prepared.counts.count,
        stride: MemoryLayout<SIMD4<UInt32>>.stride
      ),
      prepared.outputByteCount,
    ]
    var total: UInt64 = 0
    for length in lengths {
      let modeled = device.heapBufferSizeAndAlign(length: length, options: .storageModeShared)
      guard let size = UInt64(exactly: modeled.size) else {
        throw MetalContractError.resourceSizeOverflow
      }
      let (next, overflow) = total.addingReportingOverflow(size)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      total = next
    }
    return total
  }

  @unsafe
  private func executePrepared(
    request: RenderRequest,
    prepared: PreparedExecution,
    permit: ResourceReservationPermit
  ) throws -> MetalExecutionObservation {
    let started = DispatchTime.now().uptimeNanoseconds
    guard
      let sampleBuffer = unsafe makeBuffer(prepared.samples),
      let controlBuffer = unsafe makeBuffer(prepared.controlRows),
      let vectorBuffer = unsafe makeBuffer(prepared.vectors),
      let countBuffer = unsafe makeBuffer(prepared.counts),
      let outputBuffer = device.makeBuffer(
        length: prepared.outputByteCount,
        options: .storageModeShared
      )
    else {
      throw MetalContractError.resourceAllocationFailed
    }
    let actualAllocated = try allocatedBytes([
      sampleBuffer, controlBuffer, vectorBuffer, countBuffer, outputBuffer,
    ])
    guard let commandBuffer = commandQueue.makeCommandBuffer() else {
      throw MetalContractError.commandEncodingFailed
    }
    guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
      throw MetalContractError.commandEncodingFailed
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(sampleBuffer, offset: 0, index: 0)
    encoder.setBuffer(controlBuffer, offset: 0, index: 1)
    encoder.setBuffer(vectorBuffer, offset: 0, index: 2)
    encoder.setBuffer(countBuffer, offset: 0, index: 3)
    encoder.setBuffer(outputBuffer, offset: 0, index: 4)
    let threadWidth = max(1, min(pipeline.threadExecutionWidth, request.viewport.columns))
    let threadHeight = max(
      1,
      min(pipeline.maxTotalThreadsPerThreadgroup / threadWidth, request.viewport.rows)
    )
    encoder.dispatchThreads(
      MTLSize(width: request.viewport.columns, height: request.viewport.rows, depth: 1),
      threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
    )
    encoder.endEncoding()
    let committed = DispatchTime.now().uptimeNanoseconds
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    guard commandBuffer.status == .completed else {
      throw MetalContractError.commandExecutionFailed
    }
    let gpuNanoseconds = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1_000_000_000
    guard gpuNanoseconds.isFinite, gpuNanoseconds > 0, gpuNanoseconds < Double(UInt64.max) else {
      throw MetalContractError.gpuTimingUnavailable
    }
    let pixels = try unsafe outputPixels(
      buffer: outputBuffer,
      count: request.viewport.pixelCount
    )
    let readbackBytes = try binary64Bytes(pixels)
    let readback = try RenderReadback(
      viewport: request.viewport,
      profile: request.outputProfile,
      storage: ImmutableByteStorage(
        copying: readbackBytes,
        budget: ByteStorageBudget(maximumBytes: readbackBytes.count)
      )
    )
    let output: RenderOutput = switch request.outputIntent {
    case .offscreenReadback: .offscreenReadback(readback)
    case .presentationAndReadback: .presentationAndReadback(readback)
    case .presentationOnly: throw MetalContractError.unsupportedOutputIntent
    }
    let result = try RenderResult(
      request: request,
      output: output,
      accountedSamples: request.maximumAdmittedSamples
    )
    return MetalExecutionObservation(
      result: result,
      cpuEncodingDuration: try RenderPolicyDuration(
        nanoseconds: max(1, committed - started)
      ),
      gpuExecutionDuration: try RenderPolicyDuration(
        nanoseconds: max(1, UInt64(gpuNanoseconds.rounded(.toNearestOrEven)))
      ),
      requestedResourceBytes: permit.footprint.requestedBytes,
      accountedResourceBytes: permit.footprint.accountedBytes,
      actualAllocatedBytes: actualAllocated,
      shaderManifest: shaderManifest
    )
  }

  @unsafe
  private func makeBuffer<Element>(_ values: [Element]) -> (any MTLBuffer)? {
    unsafe values.withUnsafeBytes { bytes in
      guard let address = bytes.baseAddress else { return nil }
      return unsafe device.makeBuffer(
        bytes: address,
        length: bytes.count,
        options: .storageModeShared
      )
    }
  }

  @unsafe
  private func outputPixels(
    buffer: any MTLBuffer,
    count: Int
  ) throws -> [SIMD4<Float>] {
    let pointer = unsafe buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }

  private func binary64Bytes(_ pixels: [SIMD4<Float>]) throws -> [UInt8] {
    var bytes = [UInt8]()
    bytes.reserveCapacity(pixels.count * MemoryLayout<Double>.stride * 4)
    for pixel in pixels {
      for component in [pixel.x, pixel.y, pixel.z, pixel.w] {
        guard component.isFinite, component >= 0, component <= 1 else {
          throw MetalContractError.readbackValueInvalid
        }
        let bits = Double(component).bitPattern.littleEndian
        for shift in stride(from: 0, to: 64, by: 8) {
          bytes.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
        }
      }
    }
    return bytes
  }

  private func checkedByteCount(count: Int, stride: Int) throws -> Int {
    let (value, overflow) = count.multipliedReportingOverflow(by: stride)
    guard !overflow, value > 0 else { throw MetalContractError.resourceSizeOverflow }
    return value
  }

  private func allocatedBytes(_ buffers: [any MTLBuffer]) throws -> UInt64 {
    var total: UInt64 = 0
    for buffer in buffers {
      guard let bytes = UInt64(exactly: buffer.allocatedSize) else {
        throw MetalContractError.resourceSizeOverflow
      }
      let (next, overflow) = total.addingReportingOverflow(bytes)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      total = next
    }
    return total
  }

  private func point(_ value: FinitePoint3D) -> SIMD4<Float> {
    SIMD4(Float(value.x), Float(value.y), Float(value.z), 0)
  }

  private func vector(_ value: UnitVector3D, w: Double) -> SIMD4<Float> {
    SIMD4(Float(value.x), Float(value.y), Float(value.z), Float(w))
  }

  @unsafe
  private static func dispatchData(_ bytes: [UInt8]) -> DispatchData {
    unsafe bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
  }
}
