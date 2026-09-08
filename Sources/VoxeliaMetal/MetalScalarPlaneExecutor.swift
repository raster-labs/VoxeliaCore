// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
@unsafe @preconcurrency import Metal
import VoxeliaExecution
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

/// Float32 computation carried in an explicit binary64 readback container.
/// This observation proves compute completion, never surface presentation.
public struct MetalScalarPlaneExecutionObservation: Sendable {
  public let result: ScalarPlaneExecutionResult
  public let cpuEncodingDuration: RenderPolicyDuration
  public let gpuExecutionDuration: RenderPolicyDuration
  public let requestedResourceBytes: UInt64
  public let accountedResourceBytes: UInt64
  public let actualAllocatedBytes: UInt64
  public let shaderManifest: MetalShaderArtifactManifest
}

extension MetalVolumeExecutor {
  /// Executes the plane pass on this executor's existing device and queue.
  /// Source corner transforms are evaluated before upload; interpolation,
  /// projection, display stages and linear-light compositing run on the GPU.
  /// Calibration retains the Imaging sampler's post-interpolation ordering.
  /// Float32 arithmetic is explicit: this is neither binary64 computation nor
  /// an integer-output equivalence promise. Inexact wide source conversion
  /// refuses. Only offscreen linearPremultipliedRGBA64 output is admitted.
  /// The sample ceiling precedes resource reservation and device allocation.
  public func executeScalarPlaneFloat32(
    request: ScalarPlaneRenderRequest,
    maximumSampleCount: UInt64,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity
  ) async throws -> MetalScalarPlaneExecutionObservation {
    try Task.checkCancellation()
    guard request.outputIntent == .offscreenReadback else {
      throw MetalContractError.unsupportedOutputIntent
    }
    guard request.outputProfile == .linearPremultipliedRGBA64 else {
      throw MetalContractError.unsupportedOutputProfile
    }
    let plan = try MetalScalarPlanePlan(request: request, maximumSampleCount: maximumSampleCount)
    var requested: UInt64 = 0
    for length in plan.lengths {
      guard length <= device.maxBufferLength else { throw MetalContractError.resourceSizeOverflow }
      let size = device.heapBufferSizeAndAlign(length: length, options: .storageModeShared).size
      guard size > 0, let bytes = UInt64(exactly: size) else {
        throw MetalContractError.resourceSizeOverflow
      }
      let rounded = try Self.roundedAllocationBytes(
        bytes, granularity: ledger.budget.allocationGranularityBytes)
      let (next, overflow) = requested.addingReportingOverflow(rounded)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      requested = next
    }
    let permit = try await ledger.reserve(reservationIdentity, requestedBytes: requested)
    do {
      let observation = try unsafe executeScalarPlane(request: request, plan: plan, permit: permit)
      try await ledger.release(permit)
      return observation
    } catch {
      try? await ledger.release(permit)
      throw error
    }
  }

  @unsafe
  private func executeScalarPlane(
    request: ScalarPlaneRenderRequest, plan: MetalScalarPlanePlan,
    permit: ResourceReservationPermit
  ) throws -> MetalScalarPlaneExecutionObservation {
    try Task.checkCancellation()
    let started = DispatchTime.now().uptimeNanoseconds
    // No whole-field CPU staging array: fill the one final device source buffer.
    guard let source = device.makeBuffer(length: plan.lengths[0], options: .storageModeShared),
      let vectors = unsafe makeBuffer(plan.vectors),
      let counts = unsafe makeBuffer(plan.counts),
      let tables = device.makeBuffer(length: plan.lengths[3], options: .storageModeShared),
      let output = device.makeBuffer(length: plan.lengths[4], options: .storageModeShared)
    else { throw MetalContractError.resourceAllocationFailed }
    let actual = try allocatedBytes([source, vectors, counts, tables, output])
    guard actual <= permit.footprint.accountedBytes else {
      throw MetalContractError.resourceAllocationFailed
    }
    try unsafe plan.fillSource(source, request: request)
    try unsafe plan.fillTables(tables)
    try Task.checkCancellation()
    guard let command = commandQueue.makeCommandBuffer(),
      let encoder = command.makeComputeCommandEncoder()
    else { throw MetalContractError.commandEncodingFailed }
    encoder.setComputePipelineState(scalarPlanePipeline)
    encoder.setBuffer(source, offset: 0, index: 0)
    encoder.setBuffer(vectors, offset: 0, index: 1)
    encoder.setBuffer(counts, offset: 0, index: 2)
    encoder.setBuffer(tables, offset: 0, index: 3)
    encoder.setBuffer(output, offset: 0, index: 4)
    let width = max(1, min(scalarPlanePipeline.threadExecutionWidth, request.viewport.columns))
    let height = max(
      1,
      min(
        4,
        min(
          scalarPlanePipeline.maxTotalThreadsPerThreadgroup / width, request.viewport.rows)))
    encoder.dispatchThreads(
      .init(width: request.viewport.columns, height: request.viewport.rows, depth: 1),
      threadsPerThreadgroup: .init(width: width, height: height, depth: 1))
    encoder.endEncoding()
    let committed = DispatchTime.now().uptimeNanoseconds
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw MetalContractError.commandExecutionFailed }
    try Task.checkCancellation()
    let duration = try gpuDuration(command)
    let bytes = try binary64Bytes(
      unsafe outputPixels(buffer: output, count: request.viewport.pixelCount))
    try Task.checkCancellation()
    let readback = try RenderReadback(
      viewport: request.viewport, profile: request.outputProfile,
      storage: .init(adopting: bytes, budget: .init(maximumBytes: bytes.count)))
    return try MetalScalarPlaneExecutionObservation(
      result: .init(
        request: request, output: .offscreenReadback(readback), accountedSamples: plan.samples),
      cpuEncodingDuration: .init(nanoseconds: max(1, committed - started)),
      gpuExecutionDuration: duration,
      requestedResourceBytes: permit.footprint.requestedBytes,
      accountedResourceBytes: permit.footprint.accountedBytes,
      actualAllocatedBytes: actual, shaderManifest: shaderManifest)
  }
}

/// Small immutable metadata; tables and native bytes retain existing storage.
/// Large allocations occur only after the shared ledger admits the entire pass.
private struct MetalScalarPlanePlan {
  let vectors: [SIMD4<Float>]
  let counts: [SIMD4<UInt32>]
  let stages: [ScalarDisplayMapping?]
  let lengths: [Int]
  let samples: UInt64

  init(request: ScalarPlaneRenderRequest, maximumSampleCount: UInt64) throws {
    let sampling = request.sampling
    let dimensions = sampling.field.volume.layout.dimensions
    // Float coordinates must distinguish adjacent integer centres. UInt32
    // shader indexing must represent the complete source and output extents.
    guard
      [
        dimensions.x, dimensions.y, dimensions.z, request.viewport.columns,
        request.viewport.rows, sampling.depth.sampleCount,
      ].allSatisfy({ (1...8_388_608).contains($0) })
    else { throw MetalContractError.unsupportedVolumeDimensions }
    let xy = try Self.product(dimensions.x, dimensions.y)
    let voxels = try Self.product(xy, dimensions.z)
    guard UInt32(exactly: voxels) != nil, UInt32(exactly: request.viewport.pixelCount) != nil else {
      throw MetalContractError.resourceSizeOverflow
    }
    let (work, overflow) = UInt64(request.viewport.pixelCount).multipliedReportingOverflow(
      by: UInt64(sampling.depth.sampleCount))
    guard !overflow else { throw ScalarPlaneContractError.workOverflow }
    guard work <= maximumSampleCount else { throw ScalarPlaneContractError.sampleBudgetExceeded }
    samples = work
    let transform = try sampling.field.volume.geometry.indexToWorld.inverted()
    let grid = sampling.grid
    let origin = try transform.transform(grid.frame.origin)
    let column = try transform.transform(grid.frame.xAxis.vector.scaled(by: grid.columnSpacing))
    let row = try transform.transform(grid.frame.yAxis.vector.scaled(by: grid.rowSpacing))
    let depth = try transform.transform(grid.frame.zAxis.vector)
    var rows = try [
      Self.vector(origin.x, origin.y, origin.z, 0),
      Self.vector(column.x, column.y, column.z, 0),
      Self.vector(row.x, row.y, row.z, 0),
      Self.vector(depth.x, depth.y, depth.z, 0),
      Self.vector(sampling.depth.firstOffset, sampling.depth.lastOffset, 1, 0),
      Self.vector(
        request.background.red, request.background.green, request.background.blue,
        request.background.opacity),
    ]
    if case .calibrated = sampling.values {
      rows[4].z = try Self.finite(sampling.field.volume.calibration.slope)
      rows[4].w = try Self.finite(sampling.field.volume.calibration.intercept)
    }
    let pipelines: [ScalarDisplayPipeline]
    switch request.mapping {
    case .intensity(let value): pipelines = [value]
    case .rgb(let value): pipelines = [value.red, value.green, value.blue]
    }
    var controls = [
      SIMD4<UInt32>(
        UInt32(dimensions.x), UInt32(dimensions.y), UInt32(dimensions.z),
        UInt32(sampling.interpolation.rawValue)),
      SIMD4<UInt32>(
        UInt32(request.viewport.columns), UInt32(request.viewport.rows),
        UInt32(sampling.depth.sampleCount), UInt32(sampling.reduction.rawValue)),
      SIMD4<UInt32>(
        UInt32(pipelines.count), UInt32(request.coverage.rawValue),
        request.mappingColorEncoding == .linearSRGB ? 0 : 1, 0),
    ]
    var descriptions = [ScalarDisplayMapping?]()
    for pipeline in pipelines {
      descriptions.append(pipeline.mapping)
      descriptions.append(pipeline.postLookup.map { .lookupTable($0) })
    }
    var tableCount = 0
    for stage in descriptions {
      var vector = SIMD4<Float>(repeating: 0)
      var header = SIMD4<UInt32>(0, 0, UInt32(tableCount), 0)
      switch stage {
      case .none: break
      case .window(let value):
        header.x = UInt32(value.function.rawValue) + 1
        header.y = UInt32(value.polarity.rawValue)
        vector = try Self.vector(
          value.centre, value.width, value.outputRange.lowerBound, value.outputRange.upperBound)
        guard vector.y > 0, value.function != .linear || (value.width == 1 || vector.y > 1) else {
          throw MetalContractError.deviceScalarConversionInexact
        }
      case .lookupTable(let value):
        header.x = UInt32(value.table.interpolation.rawValue) + 4
        header.y = UInt32(value.polarity.rawValue)
        header.w = UInt32(value.table.values.count)
        tableCount = try Self.sum(tableCount, value.table.values.count)
        vector = try Self.vector(
          value.table.inputOrigin, value.table.inputStep, value.outputRange.lowerBound,
          value.outputRange.upperBound)
        guard vector.y > 0 else { throw MetalContractError.deviceScalarConversionInexact }
      case .transferFunction(let value):
        header.x = 6
        header.y = UInt32(value.polarity.rawValue)
        header.w = try Self.count(value.controlPoints.count)
        tableCount = try Self.sum(tableCount, value.controlPoints.count)
        vector = try Self.vector(0, 0, value.outputRange.lowerBound, value.outputRange.upperBound)
      }
      // A representationally collapsed range cannot implement the request.
      if stage != nil, vector.z >= vector.w {
        throw MetalContractError.deviceScalarConversionInexact
      }
      controls.append(header)
      rows.append(vector)
    }
    vectors = rows
    counts = controls
    stages = descriptions
    lengths = try [
      Self.product(voxels, 4), Self.product(rows.count, 16),
      Self.product(controls.count, 16), Self.product(max(1, tableCount), 16),
      Self.product(request.viewport.pixelCount, 16),
    ]
  }

  @unsafe
  func fillSource(_ buffer: any MTLBuffer, request: ScalarPlaneRenderRequest) throws {
    let sampling = request.sampling
    let volume = sampling.field.volume
    let d = volume.layout.dimensions
    let pointer = unsafe buffer.contents().bindMemory(to: Float.self, capacity: lengths[0] / 4)
    var index = 0
    for z in 0..<d.z {
      for y in 0..<d.y {
        for x in 0..<d.x {
          if index & 255 == 0 { try Task.checkCancellation() }
          let stored = try volume.storedInteger(x: x, y: y, z: z, component: sampling.component)
          let value: Double?
          if volume.storedValueExclusion.excludes(stored) {
            value = nil
          } else if case .pipeline(let pipeline) = sampling.values {
            value = try pipeline.apply(toStoredValue: stored)
          } else {
            value = Double(stored)
          }
          let converted: Float
          if let value {
            converted = try Self.finite(value)
            if volume.layout.encoding.bytesPerComponent == 4 {
              try MetalWideScalarConversion.requireExact(value, converted: converted)
            }
          } else {
            converted = Float(bitPattern: 0x7FC0_05ED)
          }
          unsafe pointer[index] = converted
          index += 1
        }
      }
    }
  }

  @unsafe
  func fillTables(_ buffer: any MTLBuffer) throws {
    let pointer = unsafe buffer.contents().bindMemory(
      to: SIMD4<Float>.self, capacity: lengths[3] / 16)
    unsafe pointer[0] = .zero
    var index = 0
    for stage in stages {
      switch stage {
      case .lookupTable(let value):
        for output in value.table.values {
          if index & 255 == 0 { try Task.checkCancellation() }
          unsafe pointer[index] = SIMD4(0, try Self.finite(output), 0, 0)
          index += 1
        }
      case .transferFunction(let value):
        var previous: Float?
        for point in value.controlPoints {
          if index & 255 == 0 { try Task.checkCancellation() }
          let scalar = try Self.finite(point.scalar)
          if let previous, scalar <= previous {
            throw MetalContractError.deviceScalarConversionInexact
          }
          if let previous {
            // A finite pair can have a span wider than Float. Such a span
            // would turn an interior interpolation fraction into zero.
            _ = try Self.finite(Double(scalar) - Double(previous))
          }
          previous = scalar
          unsafe pointer[index] = SIMD4(scalar, try Self.finite(point.output), 0, 0)
          index += 1
        }
      default: break
      }
    }
  }

  private static func finite(_ value: Double) throws -> Float {
    let converted = Float(value)
    guard converted.isFinite else { throw MetalContractError.deviceScalarConversionNotFinite }
    return converted
  }
  private static func vector(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<
    Float
  > {
    try SIMD4(finite(x), finite(y), finite(z), finite(w))
  }
  private static func count(_ value: Int) throws -> UInt32 {
    guard let result = UInt32(exactly: value) else { throw MetalContractError.resourceSizeOverflow }
    return result
  }
  private static func product(_ a: Int, _ b: Int) throws -> Int {
    let (value, overflow) = a.multipliedReportingOverflow(by: b)
    guard !overflow, value > 0 else { throw MetalContractError.resourceSizeOverflow }
    return value
  }
  private static func sum(_ a: Int, _ b: Int) throws -> Int {
    let (value, overflow) = a.addingReportingOverflow(b)
    guard !overflow, UInt32(exactly: value) != nil else {
      throw MetalContractError.resourceSizeOverflow
    }
    return value
  }
}
