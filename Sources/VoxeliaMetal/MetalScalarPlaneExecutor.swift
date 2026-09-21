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
  /// Nil for an explicitly transient upload. Resource byte fields above cover
  /// this call's allocations; an already retained source is reported separately.
  public let residentField: MetalResidentScalarFieldHandle?
  public let residentMaskData: MetalResidentMaskDataHandle?
  public let residentScalarOverlayData: MetalResidentScalarOverlayDataHandle?
  public let residentSourceAllocatedBytes: UInt64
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
  public func executeScalarRasterFloat32(
    request: ScalarRasterRenderRequest,
    maximumSampleCount: UInt64,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity
  ) async throws -> MetalScalarPlaneExecutionObservation {
    let plan = try scalarPlanePlan(request: request, maximumSampleCount: maximumSampleCount)
    let requested = try modeledScalarPlaneBytes(plan, includingSource: true, ledger: ledger)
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

  /// Reuses a retained included-value source. The same kernel and frame path
  /// execute with four transient buffers and no source read/upload per frame.
  public func executeScalarRasterFloat32(
    request: ScalarRasterRenderRequest,
    residentField: MetalResidentScalarFieldHandle,
    residency: MetalVolumeResidency,
    maximumSampleCount: UInt64,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneExecutionObservation {
    let plan = try scalarPlanePlan(request: request, maximumSampleCount: maximumSampleCount)
    let use = try await residency.acquire(
      residentField, expectedSourceIdentity: plan.source.identity,
      expectedDeviceRegistryID: deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    var ownsUse = true
    var maskUse: MetalResidentMaskDataUseToken?
    var overlayUse: MetalResidentScalarOverlayDataUseToken?
    var resourcePermit: ResourceReservationPermit?
    do {
      maskUse = try await acquirePlaneMaskUse(request.masking, handle: residentMaskData, residency: residency, ledger: ledger)
      overlayUse = try await acquirePlaneOverlayUse(plan.scalarOverlays, handle: residentScalarOverlayData,
        residency: residency, ledger: ledger)
      try Task.checkCancellation()
      let bytes = try modeledScalarPlaneBytes(plan, includingSource: false, includingMasks: false,
        includingOverlays: false, ledger: ledger)
      let permit = try await ledger.reserve(reservationIdentity, requestedBytes: bytes)
      resourcePermit = permit
      let observation = try await executeBorrowedScalarPlane(
        request: request, plan: plan,
        use: use, maskUse: maskUse, overlayUse: overlayUse, residency: residency, permit: permit)
      try await ledger.release(permit)
      resourcePermit = nil
      if let token = overlayUse { try await residency.release(token); overlayUse = nil }
      if let token = maskUse { try await residency.release(token); maskUse = nil }
      ownsUse = false
      try await residency.release(use)
      return observation
    } catch {
      if let resourcePermit { try? await ledger.release(resourcePermit) }
      if let overlayUse { try? await residency.release(overlayUse) }
      if let maskUse { try? await residency.release(maskUse) }
      if ownsUse { try? await residency.release(use) }
      throw error
    }
  }

  /// The borrowed buffer is scoped to this helper and is gone before the outer
  /// owner releases its use token, including an optimized-Release error unwind.
  private func executeBorrowedScalarPlane(
    request: ScalarRasterRenderRequest, plan: MetalScalarPlanePlan,
    use: MetalResidentScalarFieldUseToken, maskUse: MetalResidentMaskDataUseToken?,
    overlayUse: MetalResidentScalarOverlayDataUseToken?, residency: MetalVolumeResidency,
    permit: ResourceReservationPermit
  ) async throws -> MetalScalarPlaneExecutionObservation {
    let lease = try await residency.borrow(use)
    let maskLease: MetalResidentMaskDataLease?
    if let maskUse { maskLease = try await residency.borrow(maskUse) } else { maskLease = nil }
    let overlayLease: MetalResidentScalarOverlayDataLease?
    if let overlayUse { overlayLease = try await residency.borrow(overlayUse) } else { overlayLease = nil }
    return try unsafe executeScalarPlane(
      request: request, plan: plan, permit: permit, resident: lease, residentMask: maskLease, residentOverlay: overlayLease)
  }

  private func scalarPlanePlan(
    request: ScalarRasterRenderRequest,
    maximumSampleCount: UInt64
  ) throws -> MetalScalarPlanePlan {
    try Task.checkCancellation()
    guard request.outputIntent == .offscreenReadback else {
      throw MetalContractError.unsupportedOutputIntent
    }
    guard request.outputProfile == .linearPremultipliedRGBA64 else {
      throw MetalContractError.unsupportedOutputProfile
    }
    return try MetalScalarPlanePlan(request: request, maximumSampleCount: maximumSampleCount)
  }

  func modeledScalarPlaneBytes(
    _ plan: MetalScalarPlanePlan,
    includingSource: Bool, includingMasks: Bool = true, includingOverlays: Bool = true, ledger: BoundedResourceLedger
  ) throws -> UInt64 {
    var requested: UInt64 = 0
    for (index, length) in plan.lengths.enumerated() {
      if index == 0 && !includingSource || index == plan.maskAllocationIndex && !includingMasks { continue }
      if index == plan.overlayAllocationIndex && !includingOverlays { continue }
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
    return requested
  }

  @unsafe
  private func executeScalarPlane(
    request: ScalarRasterRenderRequest, plan: MetalScalarPlanePlan,
    permit: ResourceReservationPermit, resident: MetalResidentScalarFieldLease? = nil,
    residentMask: MetalResidentMaskDataLease? = nil, residentOverlay: MetalResidentScalarOverlayDataLease? = nil
  ) throws -> MetalScalarPlaneExecutionObservation {
    let frame = try unsafe renderScalarPlaneFloat32(
      request: request, plan: plan, permit: permit, resident: resident, residentMask: residentMask, residentOverlay: residentOverlay)
    let bytes = try binary64Bytes(
      unsafe outputPixels(buffer: frame.outputBuffer, count: request.viewport.pixelCount))
    try Task.checkCancellation()
    let readback = try RenderReadback(
      viewport: request.viewport, profile: request.outputProfile,
      storage: .init(adopting: bytes, budget: .init(maximumBytes: bytes.count)))
    return try MetalScalarPlaneExecutionObservation(
      result: .init(
        request: request, output: .offscreenReadback(readback), accountedSamples: plan.samples),
      cpuEncodingDuration: frame.cpuEncodingDuration,
      gpuExecutionDuration: frame.gpuRenderDuration,
      requestedResourceBytes: permit.footprint.requestedBytes,
      accountedResourceBytes: permit.footprint.accountedBytes,
      actualAllocatedBytes: frame.actualAllocatedBytes, shaderManifest: shaderManifest,
      residentField: resident?.useToken.handle, residentMaskData: residentMask?.useToken.handle,
      residentScalarOverlayData: residentOverlay?.useToken.handle,
      residentSourceAllocatedBytes: (resident?.actualAllocatedBytes ?? 0) + (residentMask?.actualAllocatedBytes ?? 0)
        + (residentOverlay?.actualAllocatedBytes ?? 0))
  }

  /// One compute implementation for explicit readback and direct presentation.
  /// The only CPU result consumed by presentation is the bounded error word.
  @unsafe
  func renderScalarPlaneFloat32(
    request: ScalarRasterRenderRequest, plan: MetalScalarPlanePlan,
    permit: ResourceReservationPermit, resident: MetalResidentScalarFieldLease? = nil,
    physicalLifetime: MetalPhysicalAllocationLifetimeProbe? = nil, residentMask: MetalResidentMaskDataLease? = nil,
    residentOverlay: MetalResidentScalarOverlayDataLease? = nil
  ) throws -> PreparedPresentationFrame {
    try Task.checkCancellation()
    let started = DispatchTime.now().uptimeNanoseconds
    // No whole-field CPU staging array: fill the one final device source buffer.
    let source: any MTLBuffer
    if let resident {
      source = resident.buffer.buffer
    } else {
      guard let allocated = device.makeBuffer(length: plan.lengths[0], options: .storageModeShared)
      else {
        throw MetalContractError.resourceAllocationFailed
      }
      source = allocated
    }
    guard let vectors = device.makeBuffer(length: plan.lengths[1], options: .storageModeShared),
      let counts = unsafe makeBuffer(plan.counts),
      let tables = device.makeBuffer(length: plan.lengths[3], options: .storageModeShared),
      let output = device.makeBuffer(length: plan.lengths[4], options: .storageModeShared)
    else { throw MetalContractError.resourceAllocationFailed }
    let mask: (any MTLBuffer)?
    if let residentMask { mask = residentMask.buffer.buffer }
    else if let masking = request.masking {
      guard let buffer = device.makeBuffer(length: masking.selection.data.packedByteCount, options: .storageModeShared)
      else { throw MetalContractError.resourceAllocationFailed }
      try unsafe MetalVolumeMaskSource(data: masking.selection.data).fill(buffer)
      mask = buffer
    } else { mask = nil }
    let overlayBuffer: (any MTLBuffer)?
    if let residentOverlay { overlayBuffer = residentOverlay.buffer.buffer }
    else if let overlay = plan.scalarOverlays {
      guard let buffer = device.makeBuffer(length: overlay.source.byteCount, options: .storageModeShared)
      else { throw MetalContractError.resourceAllocationFailed }
      try unsafe overlay.source.fill(buffer)
      overlayBuffer = buffer
    } else { overlayBuffer = nil }
    let transientMasks = residentMask == nil ? mask.map { [$0] } ?? [] : []
    let transientOverlays = residentOverlay == nil ? overlayBuffer.map { [$0] } ?? [] : []
    let frameBuffers = [vectors, counts, tables, output] + transientMasks + transientOverlays
    let actual = try allocatedBytes(resident == nil ? [source] + frameBuffers : frameBuffers)
    guard actual <= permit.footprint.accountedBytes else {
      throw MetalContractError.resourceAllocationFailed
    }
    if resident == nil { try unsafe plan.source.fill(source) }
    try unsafe plan.fillVectors(vectors)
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
    encoder.setBuffer(counts, offset: plan.errorRow * 16, index: 5)
    encoder.setBuffer(mask ?? counts, offset: 0, index: 6)
    encoder.setBuffer(overlayBuffer ?? counts, offset: 0, index: 7)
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
    let fault = unsafe counts.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)[plan.errorRow].x
    guard fault == 0 else {
      if request.outputIntent == .offscreenReadback { throw MetalContractError.readbackValueInvalid }
      throw ScalarPlaneContractError.invalidMappedIntensity
    }
    let encoding: MetalFrameDisplayEncoding
    if request.outputIntent == .presentationOnly {
      // The display pass receives a neutral extent header only. It does not
      // declare or interpret the plane compute vectors, stages or reduction.
      unsafe counts.contents().assumingMemoryBound(to: SIMD4<UInt32>.self)[0] = .init(
        UInt32(request.viewport.columns), UInt32(request.viewport.rows), 0, 0)
      encoding = .quantizedSRGB8
    } else {
      encoding = .linearWithSpatialDither // Unused by explicit offscreen readback.
    }
    let retained = (resident == nil ? [source, tables] : [tables]) + transientMasks + transientOverlays
    return try PreparedPresentationFrame(
      outputBuffer: output, countBuffer: counts, vectorBuffer: vectors,
      cpuEncodingDuration: .init(nanoseconds: max(1, committed - started)),
      gpuRenderDuration: duration, actualAllocatedBytes: actual,
      retainedBuffers: retained, physicalLifetime: physicalLifetime,
      trackedAllocationCount: physicalLifetime == nil ? 0 : (resident == nil ? 5 : 4) + transientMasks.count + transientOverlays.count,
      displayEncoding: encoding)
  }
}

/// Small immutable metadata; tables and native bytes retain existing storage.
/// Large allocations occur only after the shared ledger admits the entire pass.
struct MetalScalarPlanePlan {
  let vectors: [SIMD4<Float>]
  let counts: [SIMD4<UInt32>]
  let stages: [ScalarDisplayMapping?]
  let lengths: [Int]
  let samples: UInt64
  let errorRow: Int
  let source: MetalScalarFieldSource
  let nearestCoordinates: MetalPlaneNearestCoordinates?
  let nearestStartWord: Int
  let rowCoordinates: MetalScalarRowCoordinates?
  let scalarOverlays: MetalScalarOverlayPlan?
  let overlayCoordinateStartWord: Int
  let maskAllocationIndex: Int?
  let overlayAllocationIndex: Int?

  init(request: ScalarPlaneRenderRequest, maximumSampleCount: UInt64) throws {
    try self.init(request: request.rasterRequest, maximumSampleCount: maximumSampleCount)
  }

  init(request: ScalarRasterRenderRequest, maximumSampleCount: UInt64) throws {
    let sampling = request.sampling
    source = try MetalScalarFieldSource(
      field: sampling.field, component: sampling.component, values: sampling.values)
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
    let maskWork = try request.masking?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0
    let (totalWork, totalOverflow) = work.addingReportingOverflow(UInt64(maskWork))
    let overlayWork = try request.scalarOverlays?.maximumSampleCount(pixelCount: request.viewport.pixelCount) ?? 0
    let (completeWork, overlayOverflow) = totalWork.addingReportingOverflow(UInt64(overlayWork))
    guard !overflow, !totalOverflow, !overlayOverflow else { throw ScalarPlaneContractError.workOverflow }
    guard completeWork <= maximumSampleCount else { throw ScalarPlaneContractError.sampleBudgetExceeded }
    samples = completeWork
    let transform = try sampling.field.volume.geometry.indexToWorld.inverted()
    let grid = sampling.geometry
    let frame: CartesianFrame3D
    let columnSpacing: Double
    let rowSpacing: Double
    switch grid {
    case .plane(let plane):
      frame = plane.frame; columnSpacing = plane.columnSpacing; rowSpacing = plane.rowSpacing
      rowCoordinates = nil
    case .rows(let explicit):
      frame = explicit.frames[0]; columnSpacing = explicit.columnSpacing; rowSpacing = 0
      rowCoordinates = try MetalScalarRowCoordinates(rows: explicit, transform: transform,
        depth: sampling.depth, masking: request.masking)
    }
    let origin = try transform.transform(frame.origin)
    let column = try transform.transform(frame.xAxis.vector.scaled(by: columnSpacing))
    let row = try transform.transform(frame.yAxis.vector.scaled(by: rowSpacing))
    let depth = try transform.transform(frame.zAxis.vector)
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
        request.mappingColorEncoding == .linearSRGB ? 0 : 1,
        request.outputProfile == .displayPremultipliedRGBA8 ? UInt32(request.rounding.rawValue) + 1 : 0),
    ]
    let hasOutputMapping = pipelines.contains { $0.outputMapping != nil }
    if hasOutputMapping { controls[2].w |= 0x200 }
    var descriptions = [ScalarDisplayMapping?]()
    for pipeline in pipelines {
      descriptions.append(pipeline.mapping)
      descriptions.append(pipeline.postLookup.map { .lookupTable($0) })
      if hasOutputMapping { descriptions.append(pipeline.outputMapping) }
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
    // Preserve the linear packet layout. Nearest uses shared Imaging selection
    // written into the existing tables allocation after resource admission.
    rows += try MetalPlaneCoordinatePrecision.rows(
      origin: origin, column: column, row: row, depth: depth, sampling: sampling.depth)
    nearestCoordinates = try sampling.interpolation == .nearest ? MetalPlaneNearestCoordinates(sampling) : nil
    nearestStartWord = try Self.product(max(1, tableCount), 4)
    if let nearestCoordinates {
      controls.append(SIMD4(nearestCoordinates.flags, try Self.count(nearestStartWord), 0, 0))
    }
    if let masking = request.masking {
      rows += try MetalPlaneMasking.rows(masking, frame: frame,
        columns: grid.columns, rows: rowCoordinates == nil ? grid.rows : 1,
        columnSpacing: columnSpacing, rowSpacing: rowSpacing)
      controls[2].w |= 0x100
      controls.append(SIMD4(UInt32(masking.depth.sampleCount), UInt32(masking.reduction.rawValue), 0, 0))
    }
    let rowDescriptorIndex = rowCoordinates == nil ? nil : controls.count
    if let rowCoordinates {
      controls[2].w |= 0x400
      controls.append(SIMD4(try Self.count(rows.count), try Self.count(rowCoordinates.stride), 0, 0))
    }
    overlayCoordinateStartWord = try Self.sum(nearestStartWord, nearestCoordinates?.wordCount ?? 0)
    if let overlays = request.scalarOverlays {
      let overlay = try MetalScalarOverlayPlan(overlays, geometry: grid,
        maximumDataBytes: Int(UInt32.max), maximumCoordinateBytes: Int(UInt32.max))
      scalarOverlays = overlay
      controls[2].w |= 0x800
      controls.append(SIMD4(try Self.count(overlays.layers.count), try Self.count(rows.count),
        try Self.count(controls.count + 1), 0))
      controls += try overlay.relocatedControls(startWord: overlayCoordinateStartWord)
      rows += overlay.vectors
      if let rowDescriptorIndex { controls[rowDescriptorIndex].x = try Self.count(rows.count) }
    } else { scalarOverlays = nil }
    if let order = request.overlayOrder {
      controls[2].w |= 0x1000
      controls.append(SIMD4(try Self.count(order.entries.count), 0, 0, 0))
      for entry in order.entries {
        try Task.checkCancellation()
        switch entry {
        case .maskAppearance(let index): controls.append(SIMD4(0, try Self.count(index), 0, 0))
        case .scalarLayer(let index): controls.append(SIMD4(1, try Self.count(index), 0, 0))
        }
      }
    }
    errorRow = controls.count
    controls.append(.zero) // GPU error word has a disjoint row in the same allocation.
    vectors = rows
    counts = controls
    stages = descriptions
    let coordinateWords = try Self.sum(nearestCoordinates?.wordCount ?? 0, scalarOverlays?.coordinateWordCount ?? 0)
    let coordinateRows = coordinateWords / 4 + (coordinateWords % 4 == 0 ? 0 : 1)
    let allTableRows = try Self.sum(max(1, tableCount), coordinateRows)
    var allocations = try [
      Self.product(voxels, 4), Self.product(try Self.sum(rows.count, rowCoordinates?.vectorCount ?? 0), 16),
      Self.product(controls.count, 16), Self.product(allTableRows, 16),
      Self.product(request.viewport.pixelCount, 16),
    ]
    maskAllocationIndex = request.masking == nil ? nil : allocations.count
    if let masking = request.masking { allocations.append(masking.selection.data.packedByteCount) }
    overlayAllocationIndex = scalarOverlays == nil ? nil : allocations.count
    if let scalarOverlays { allocations.append(scalarOverlays.source.byteCount) }
    lengths = allocations
  }

  @unsafe
  func fillVectors(_ buffer: any MTLBuffer) throws {
    let pointer = unsafe buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: lengths[1] / 16)
    for (index, value) in vectors.enumerated() { unsafe pointer[index] = value }
    try unsafe rowCoordinates?.fill(buffer, startVector: vectors.count)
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
    try unsafe nearestCoordinates?.fill(buffer, startWord: nearestStartWord)
    try unsafe scalarOverlays?.fillCoordinates(buffer, startWord: overlayCoordinateStartWord)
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

extension MetalVolumeExecutor {
  public func executeScalarPlaneFloat32(request: ScalarPlaneRenderRequest,
    maximumSampleCount: UInt64, ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity) async throws -> MetalScalarPlaneExecutionObservation {
    try await executeScalarRasterFloat32(request: request.rasterRequest, maximumSampleCount: maximumSampleCount,
      ledger: ledger, reservationIdentity: reservationIdentity)
  }

  public func executeScalarPlaneFloat32(request: ScalarPlaneRenderRequest,
    residentField: MetalResidentScalarFieldHandle, residency: MetalVolumeResidency,
    maximumSampleCount: UInt64, ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil) async throws -> MetalScalarPlaneExecutionObservation {
    try await executeScalarRasterFloat32(request: request.rasterRequest, residentField: residentField,
      residency: residency, maximumSampleCount: maximumSampleCount, ledger: ledger,
      reservationIdentity: reservationIdentity, residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)
  }
}

extension MetalVolumeExecutor {
  @unsafe
  func renderScalarPlaneFloat32(request: ScalarPlaneRenderRequest, plan: MetalScalarPlanePlan,
    permit: ResourceReservationPermit, resident: MetalResidentScalarFieldLease? = nil,
    physicalLifetime: MetalPhysicalAllocationLifetimeProbe? = nil,
    residentMask: MetalResidentMaskDataLease? = nil) throws -> PreparedPresentationFrame {
    try unsafe renderScalarPlaneFloat32(request: request.rasterRequest, plan: plan, permit: permit,
      resident: resident, physicalLifetime: physicalLifetime, residentMask: residentMask)
  }
}

public typealias MetalScalarRasterExecutionObservation = MetalScalarPlaneExecutionObservation
