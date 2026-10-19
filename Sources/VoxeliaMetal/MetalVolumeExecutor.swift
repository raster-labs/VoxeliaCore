// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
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

public struct MetalExecutionObservation: Sendable {
  public let result: RenderResult
  public let cpuEncodingDuration: RenderPolicyDuration
  public let gpuExecutionDuration: RenderPolicyDuration
  public let requestedResourceBytes: UInt64
  public let accountedResourceBytes: UInt64
  public let actualAllocatedBytes: UInt64
  public let shaderManifest: MetalShaderArtifactManifest
}

public struct MetalDirectPresentationObservation: Sendable {
  public let result: RenderResult
  public let presented: RenderPresentedObservation
  public let cpuEncodingDuration: RenderPolicyDuration
  public let gpuRenderDuration: RenderPolicyDuration
  public let gpuPresentationDuration: RenderPolicyDuration
  public let requestedResourceBytes: UInt64
  public let accountedResourceBytes: UInt64
  public let actualAllocatedBytes: UInt64
  public let shaderManifest: MetalShaderArtifactManifest
}

public enum MetalDirectPresentationDecision: Sendable {
  case presented(MetalDirectPresentationObservation)
  case executionSuppressed(ExecutionSuppressionReason)
  case presentationSuppressed(RenderPresentationSuppressionReason)
}

public struct MetalResidentDirectPresentationObservation: Sendable {
  public let residentVolume: MetalResidentVolumeHandle
  public let result: RenderResult
  public let presented: RenderPresentedObservation
  public let cpuEncodingDuration: RenderPolicyDuration
  public let gpuRenderDuration: RenderPolicyDuration
  public let gpuPresentationDuration: RenderPolicyDuration
  public let transientRequestedResourceBytes: UInt64
  public let transientAccountedResourceBytes: UInt64
  public let transientActualAllocatedBytes: UInt64
  public let residentActualAllocatedBytes: UInt64
  public let transientPhysicalAllocationCount: UInt64
  public let transientPhysicalReleaseCount: UInt64
  public let transientHighWaterPhysicalAllocationCount: Int
  public let shaderManifest: MetalShaderArtifactManifest
  /// True when the frame marched with the session's block ranges bound and
  /// the material carries a fully transparent scalar span, so the resident
  /// march stepped over samples that classify to exactly zero opacity. The
  /// output is byte-identical to the unskipped march either way.
  public let emptySpaceSkipping: Bool
  /// Bytes the session's ledger accounts for the resident block ranges after
  /// this frame; zero when the frame carried none. They are outside the
  /// resident volume footprint and the preflight.
  public let blockRangeBytes: UInt64
}

public enum MetalResidentDirectPresentationDecision: Sendable {
  case presented(MetalResidentDirectPresentationObservation)
  case executionSuppressed(ExecutionSuppressionReason)
  case presentationSuppressed(RenderPresentationSuppressionReason)
}

private final class MetalCallbackBox<Value: Sendable>: @unchecked Sendable {
  private enum State {
    case awaiting
    case recorded(Value)
    case waiting(CheckedContinuation<Value?, Never>)
    case finished
  }

  private let lock = NSLock()
  private var state = State.awaiting

  func record(_ value: Value) {
    var continuation: CheckedContinuation<Value?, Never>?
    lock.lock()
    switch state {
    case .awaiting:
      state = .recorded(value)
    case .waiting(let waiting):
      state = .finished
      continuation = waiting
    case .recorded, .finished:
      break
    }
    lock.unlock()
    continuation?.resume(returning: value)
  }

  func wait() async -> Value? {
    await withCheckedContinuation { continuation in
      var immediate: Value?
      var shouldResume = false
      var shouldStartTimeout = false
      lock.lock()
      switch state {
      case .awaiting:
        state = .waiting(continuation)
        shouldStartTimeout = true
      case .recorded(let value):
        state = .finished
        immediate = value
        shouldResume = true
      case .waiting, .finished:
        state = .finished
        shouldResume = true
      }
      lock.unlock()
      if shouldResume {
        continuation.resume(returning: immediate)
      } else if shouldStartTimeout {
        Task.detached { [weak self] in
          try? await Task.sleep(for: .seconds(2))
          self?.timeout()
        }
      }
    }
  }

  func recordedValue() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    if case .recorded(let value) = state { return value }
    return nil
  }

  private func timeout() {
    var continuation: CheckedContinuation<Value?, Never>?
    lock.lock()
    if case .waiting(let waiting) = state {
      state = .finished
      continuation = waiting
    }
    lock.unlock()
    continuation?.resume(returning: nil)
  }
}

public actor MetalVolumeExecutor {
  public nonisolated let deviceRegistryID: UInt64

  let device: any MTLDevice
  let commandQueue: any MTLCommandQueue
  let scalarPlanePipeline: any MTLComputePipelineState
  private let pipeline: any MTLComputePipelineState
  private let presentationPipeline: any MTLRenderPipelineState
  private let encodedSRGB8PresentationPipeline: any MTLRenderPipelineState
  let shaderManifest: MetalShaderArtifactManifest
  let presentationObservers = MetalPresentationObservers()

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
    guard
      let presentationVertex = library.makeFunction(
        name: MetalShaderAuthority.presentationVertexEntryPoint
      )
    else {
      throw MetalContractError.shaderEntryPointMissing
    }
    let presentationFragment = try MetalPresentationQuantization.fragment(in: library)
    do {
      pipeline = try device.makeComputePipelineState(function: function)
    } catch {
      throw MetalContractError.shaderEntryPointMissing
    }
    guard let planeFunction = library.makeFunction(name: MetalShaderAuthority.scalarPlaneEntryPoint) else {
      throw MetalContractError.shaderEntryPointMissing
    }
    do {
      scalarPlanePipeline = try device.makeComputePipelineState(function: planeFunction)
    } catch {
      throw MetalContractError.shaderEntryPointMissing
    }
    let presentationDescriptor = MTLRenderPipelineDescriptor()
    presentationDescriptor.vertexFunction = presentationVertex
    presentationDescriptor.fragmentFunction = presentationFragment
    presentationDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
    do {
      presentationPipeline = try device.makeRenderPipelineState(
        descriptor: presentationDescriptor
      )
    } catch {
      throw MetalContractError.presentationPipelineUnavailable
    }
    guard let encodedFragment = library.makeFunction(
      name: MetalShaderAuthority.encodedSRGB8FragmentEntryPoint)
    else { throw MetalContractError.shaderEntryPointMissing }
    presentationDescriptor.fragmentFunction = encodedFragment
    do {
      encodedSRGB8PresentationPipeline = try device.makeRenderPipelineState(
        descriptor: presentationDescriptor)
    } catch { throw MetalContractError.presentationPipelineUnavailable }
    self.device = device
    deviceRegistryID = device.registryID
    self.commandQueue = commandQueue
    shaderManifest = artifact.manifest
  }

  public func makeVolumeResidency(
    identity: MetalVolumeResidencyIdentity,
    ledger: BoundedResourceLedger
  ) -> MetalVolumeResidency {
    MetalVolumeResidency(
      residencyIdentity: identity,
      ledger: ledger,
      device: device
    )
  }

  func modeledResidentPresentationRequestedBytes(
    request: RenderRequest,
    perAllocationGranularityBytes: UInt64
  ) throws -> UInt64 {
    try Task.checkCancellation()
    try validatePresentation(request)
    return try modeledResidentFrameResourceBytes(
      for: residentPresentationAllocationShape(request),
      perAllocationGranularityBytes: perAllocationGranularityBytes
    )
  }

  public func execute(
    request: RenderRequest,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity
  ) async throws -> MetalExecutionObservation {
    try Task.checkCancellation()
    try validate(request)
    let prepared = try prepare(request)
    let requestedBytes = try modeledResourceBytes(
      for: prepared,
      outputOptions: .storageModeShared
    )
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

  public func executePresentation(
    scheduled: ScheduledRenderRequest,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    history: MetalPresentationHistory? = nil,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil
  ) async throws -> MetalDirectPresentationDecision {
    try Task.checkCancellation()
    // The opt-in overlap is a scalar plane/raster lane; volume history keeps its single owner.
    guard target.maximumInFlightPresentations == 1 else {
      throw RenderingContractError.invalidPresentationCapacity
    }
    let request = scheduled.request
    try validatePresentation(request)
    switch try await executionGate.admissionDecision(for: scheduled.ticket) {
    case .suppressed(let reason):
      return .executionSuppressed(reason)
    case .admitted:
      break
    }
    let targetDescriptor = await target.descriptor
    let historyBuffer = try await preparedHistoryBuffer(
      for: request, history: history, ledger: ledger, directive: .blend
    )
    let prepared = try prepare(request, history: history)
    let requestedBytes = try modeledResourceBytes(
      for: prepared,
      outputOptions: .storageModePrivate,
      perAllocationGranularityBytes: ledger.budget.allocationGranularityBytes
    )
    let resourcePermit = try await ledger.reserve(
      reservationIdentity,
      requestedBytes: requestedBytes
    )
    do {
      let decision = try await unsafe performTransientPresentationWork(
        scheduled: scheduled, request: request, prepared: prepared,
        permit: resourcePermit, executionGate: executionGate,
        presentationAuthority: presentationAuthority, target: target,
        targetDescriptor: targetDescriptor, history: history, historyBuffer: historyBuffer,
        evidence: evidence, onGlass: onGlass)
      try await ledger.release(resourcePermit)
      return decision
    } catch {
      try? await ledger.release(resourcePermit)
      throw error
    }
  }

  /// Keep every transient Metal object within this scope before releasing the
  /// enclosing ledger permit, on success, suppression and throwable unwind.
  @unsafe
  private func performTransientPresentationWork(
    scheduled: ScheduledRenderRequest,
    request: RenderRequest,
    prepared: PreparedExecution,
    permit: ResourceReservationPermit,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    targetDescriptor: RenderPresentationTargetDescriptor,
    history: MetalPresentationHistory?,
    historyBuffer: (any MTLBuffer)?,
    evidence: RenderPresentationEvidence,
    onGlass: OnGlassSink?
  ) async throws -> MetalDirectPresentationDecision {
    let frame = try unsafe renderPreparedForPresentation(
      request: request, prepared: prepared, permit: permit)
    let result = try RenderResult(
      request: request, output: .presentationCompleted,
      accountedSamples: request.maximumAdmittedSamples)
    let decision = try await unsafe presentCompletedFrame(
      ticket: scheduled.ticket, result: .volume(result), frame: frame,
      executionGate: executionGate, presentationAuthority: presentationAuthority,
      target: target, targetDescriptor: targetDescriptor, history: historyBuffer,
      evidence: evidence, onGlass: onGlass)
    switch decision {
    case .executionSuppressed(let reason): return .executionSuppressed(reason)
    case .presentationSuppressed(let reason): return .presentationSuppressed(reason)
    case .presented(let observation):
      if request.quality.presentationHistoryWeight > 0 {
        history?.markPresented(
          camera: request.scene.camera,
          contentIdentity: request.scene.presentationContentIdentity,
          rayRaster: request.rayRaster)
      }
      return .presented(
        MetalDirectPresentationObservation(
          result: result, presented: observation.presented,
          cpuEncodingDuration: frame.cpuEncodingDuration,
          gpuRenderDuration: frame.gpuRenderDuration,
          gpuPresentationDuration: observation.gpuDuration,
          requestedResourceBytes: permit.footprint.requestedBytes,
          accountedResourceBytes: permit.footprint.accountedBytes,
          actualAllocatedBytes: frame.actualAllocatedBytes,
          shaderManifest: shaderManifest))
    }
  }

  public func executeResidentPresentation(
    scheduled: ScheduledRenderRequest,
    residentVolume: MetalResidentVolumeHandle,
    residency: MetalVolumeResidency,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    history: MetalPresentationHistory? = nil,
    blockRanges: MetalResidentBlockRanges? = nil,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil,
    historyDirective: RenderPresentationHistoryDirective = .blend,
    residentMaskData: MetalResidentMaskDataHandle? = nil
  ) async throws -> MetalResidentDirectPresentationDecision {
    try Task.checkCancellation()
    // The opt-in overlap is a scalar plane/raster lane; volume history keeps its single owner.
    guard target.maximumInFlightPresentations == 1 else {
      throw RenderingContractError.invalidPresentationCapacity
    }
    let request = scheduled.request
    try validatePresentation(request)
    switch try await executionGate.admissionDecision(for: scheduled.ticket) {
    case .suppressed(let reason):
      return .executionSuppressed(reason)
    case .admitted:
      break
    }
    try blockRanges?.beginUse()
    defer { blockRanges?.endUse() }
    let targetDescriptor = await target.descriptor
    let historyBuffer = try await preparedResidentHistoryBuffer(
      for: request, history: history, blockRanges: blockRanges,
      ledger: ledger, directive: historyDirective
    )
    let useToken = try await residency.acquire(
      residentVolume,
      expectedVolumeIdentity: request.scene.volume.contentIdentity,
      expectedDeviceRegistryID: device.registryID,
      expectedLedgerIdentity: ledger.ledgerIdentity
    )
    var transientPermit: ResourceReservationPermit?
    var maskUseToken: MetalResidentMaskDataUseToken?
    var useReleased = false
    let physicalLifetime = MetalPhysicalAllocationLifetimeProbe()
    do {
      if let masking = request.scene.masking {
        guard let residentMaskData else { throw MetalContractError.residentVolumeMissing }
        maskUseToken = try await residency.acquire(residentMaskData,
          expectedDataIdentity: masking.data.contentIdentity,
          expectedDeviceRegistryID: device.registryID, expectedLedgerIdentity: ledger.ledgerIdentity)
      } else if residentMaskData != nil {
        throw MetalContractError.residentVolumeContentMismatch
      }
      let requestedBytes = try modeledResidentFrameResourceBytes(
        for: residentPresentationAllocationShape(request),
        perAllocationGranularityBytes: ledger.budget.allocationGranularityBytes
      )
      do {
        transientPermit = try await ledger.reserve(
          reservationIdentity,
          requestedBytes: requestedBytes
        )
      } catch StorageContractError.resourceBudgetExceeded {
        guard try await blockRanges?.releaseIfSoleUser(ledger: ledger) == true else {
          throw MetalContractError.residentVolumeBudgetExceeded
        }
        do {
          transientPermit = try await ledger.reserve(
            reservationIdentity, requestedBytes: requestedBytes
          )
        } catch StorageContractError.resourceBudgetExceeded {
          throw MetalContractError.residentVolumeBudgetExceeded
        }
      }
      guard let permit = transientPermit else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      // The session's block ranges are prepared from the resident samples
      // after the frame's own reservation, so a ledger budgeted to exactly the
      // preflighted peak still admits the frame: ranges the budget cannot
      // admit leave this frame unskipped, disclosed, never refused. A set
      // computed from another volume is recomputed here, never bound.
      let rangeBuffer = try await preparedBlockRangeBuffer(
        for: request,
        blockRanges: blockRanges,
        lease: residency.borrow(useToken),
        ledger: ledger
      )
      let prepared = try prepareResident(
        request,
        history: history,
        directive: historyDirective,
        blockRanges: rangeBuffer == nil ? nil : blockRanges
      )
      let decision = try await unsafe performResidentPresentationWork(
        scheduled: scheduled,
        request: request,
        prepared: prepared,
        useToken: useToken,
        maskUseToken: maskUseToken,
        residency: residency,
        executionGate: executionGate,
        presentationAuthority: presentationAuthority,
        target: target,
        targetDescriptor: targetDescriptor,
        permit: permit,
        physicalLifetime: physicalLifetime,
        historyBuffer: historyBuffer,
        blockRanges: rangeBuffer,
        evidence: evidence,
        onGlass: onGlass
      )
      if case .presented = decision,
         Self.writesPresentationHistory(request.quality, directive: historyDirective) {
        history?.markPresented(
          camera: request.scene.camera,
          contentIdentity: request.scene.presentationContentIdentity,
          rayRaster: request.rayRaster
        )
      }
      let lifetime = physicalLifetime.snapshot()
      guard lifetime.liveAllocationCount == 0,
            !lifetime.hasAccountingViolation else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let admittedRequestedBytes = permit.footprint.requestedBytes
      let accountedBytes = permit.footprint.accountedBytes
      try await ledger.release(permit)
      transientPermit = nil
      if let token = maskUseToken {
        try await residency.release(token)
        maskUseToken = nil
      }
      try await residency.release(useToken)
      useReleased = true
      switch decision {
      case .executionSuppressed(let reason):
        return .executionSuppressed(reason)
      case .presentationSuppressed(let reason):
        return .presentationSuppressed(reason)
      case .presented(let facts):
        return .presented(
          MetalResidentDirectPresentationObservation(
            residentVolume: residentVolume,
            result: facts.result,
            presented: facts.presented,
            cpuEncodingDuration: facts.cpuEncodingDuration,
            gpuRenderDuration: facts.gpuRenderDuration,
            gpuPresentationDuration: facts.gpuPresentationDuration,
            transientRequestedResourceBytes: admittedRequestedBytes,
            transientAccountedResourceBytes: accountedBytes,
            transientActualAllocatedBytes: facts.transientActualAllocatedBytes,
            residentActualAllocatedBytes: facts.residentActualAllocatedBytes,
            transientPhysicalAllocationCount: lifetime.lifetimeAllocationCount,
            transientPhysicalReleaseCount: lifetime.lifetimeReleaseCount,
            transientHighWaterPhysicalAllocationCount: lifetime.highWaterAllocationCount,
            shaderManifest: shaderManifest,
            emptySpaceSkipping: Self.emptySpaceSkipping(prepared),
            blockRangeBytes: rangeBuffer == nil ? 0 : blockRanges?.accountedBytes ?? 0
          )
        )
      }
    } catch {
      let lifetime = physicalLifetime.snapshot()
      let physicalOwnershipEnded = lifetime.liveAllocationCount == 0
        && !lifetime.hasAccountingViolation
      if physicalOwnershipEnded, let transientPermit {
        try? await ledger.release(transientPermit)
      }
      if let maskUseToken { try? await residency.release(maskUseToken) }
      if !useReleased {
        try? await residency.release(useToken)
      }
      if !physicalOwnershipEnded {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      throw error
    }
  }

  @unsafe
  private func performResidentPresentationWork(
    scheduled: ScheduledRenderRequest,
    request: RenderRequest,
    prepared: PreparedResidentExecution,
    useToken: MetalResidentVolumeUseToken,
    maskUseToken: MetalResidentMaskDataUseToken?,
    residency: MetalVolumeResidency,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    targetDescriptor: RenderPresentationTargetDescriptor,
    permit: ResourceReservationPermit,
    physicalLifetime: MetalPhysicalAllocationLifetimeProbe,
    historyBuffer: (any MTLBuffer)? = nil,
    blockRanges: (any MTLBuffer)? = nil,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil
  ) async throws -> ResidentPresentationWorkDecision {
    let residentLease = try await residency.borrow(useToken)
    let maskLease: MetalResidentMaskDataLease?
    if let maskUseToken { maskLease = try await residency.borrow(maskUseToken) } else { maskLease = nil }
    let frame = try unsafe renderResidentForPresentation(
      request: request, prepared: prepared, resident: residentLease,
      permit: permit, physicalLifetime: physicalLifetime, blockRanges: blockRanges, maskLease: maskLease)
    let result = try RenderResult(
      request: request, output: .presentationCompleted,
      accountedSamples: request.maximumAdmittedSamples)
    let decision = try await unsafe presentCompletedFrame(
      ticket: scheduled.ticket, result: .volume(result), frame: frame,
      executionGate: executionGate, presentationAuthority: presentationAuthority,
      target: target, targetDescriptor: targetDescriptor, history: historyBuffer,
      evidence: evidence, onGlass: onGlass)
    switch decision {
    case .executionSuppressed(let reason): return .executionSuppressed(reason)
    case .presentationSuppressed(let reason): return .presentationSuppressed(reason)
    case .presented(let observation):
      return .presented(
        ResidentPresentationFacts(
          result: result, presented: observation.presented,
          cpuEncodingDuration: frame.cpuEncodingDuration,
          gpuRenderDuration: frame.gpuRenderDuration,
          gpuPresentationDuration: observation.gpuDuration,
          transientActualAllocatedBytes: frame.actualAllocatedBytes,
          residentActualAllocatedBytes: residentLease.actualAllocatedBytes + (maskLease?.actualAllocatedBytes ?? 0)))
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

  private func validatePresentation(_ request: RenderRequest) throws {
    let dimensions = request.scene.volume.layout.dimensions
    guard dimensions.x >= 2, dimensions.y >= 2, dimensions.z >= 2 else {
      throw MetalContractError.unsupportedVolumeDimensions
    }
    guard request.outputProfile == .displayPremultipliedRGBA8 else {
      throw MetalContractError.unsupportedOutputProfile
    }
    guard request.outputIntent == .presentationOnly else {
      throw MetalContractError.unsupportedOutputIntent
    }
  }

  private struct PreparedExecution {
    let samples: [Float]
    let controlRows: [SIMD4<Float>]
    let vectors: [SIMD4<Float>]
    let counts: [SIMD4<UInt32>]
    let outputByteCount: Int
    let masking: RenderVolumeMasking?
  }

  final class PreparedPresentationFrame: @unchecked Sendable {
    let outputBuffer: any MTLBuffer
    let countBuffer: any MTLBuffer
    let vectorBuffer: any MTLBuffer
    let cpuEncodingDuration: RenderPolicyDuration
    let gpuRenderDuration: RenderPolicyDuration
    let actualAllocatedBytes: UInt64
    let displayEncoding: MetalFrameDisplayEncoding
    private let retainedBuffers: [any MTLBuffer]
    private let physicalLifetime: MetalPhysicalAllocationLifetimeProbe?
    private let trackedAllocationCount: Int

    init(
      outputBuffer: any MTLBuffer,
      countBuffer: any MTLBuffer,
      vectorBuffer: any MTLBuffer,
      cpuEncodingDuration: RenderPolicyDuration,
      gpuRenderDuration: RenderPolicyDuration,
      actualAllocatedBytes: UInt64,
      retainedBuffers: [any MTLBuffer] = [],
      physicalLifetime: MetalPhysicalAllocationLifetimeProbe? = nil,
      trackedAllocationCount: Int = 0,
      displayEncoding: MetalFrameDisplayEncoding = .linearWithSpatialDither
    ) {
      self.outputBuffer = outputBuffer
      self.countBuffer = countBuffer
      self.vectorBuffer = vectorBuffer
      self.cpuEncodingDuration = cpuEncodingDuration
      self.gpuRenderDuration = gpuRenderDuration
      self.actualAllocatedBytes = actualAllocatedBytes
      self.displayEncoding = displayEncoding
      self.retainedBuffers = retainedBuffers
      self.physicalLifetime = physicalLifetime
      self.trackedAllocationCount = trackedAllocationCount
      if trackedAllocationCount > 0 {
        physicalLifetime?.acquire(allocationCount: trackedAllocationCount)
      }
    }

    deinit {
      if trackedAllocationCount > 0 {
        physicalLifetime?.release(allocationCount: trackedAllocationCount)
      }
    }
  }

  private final class MetalTransientAllocationLifetime: @unchecked Sendable {
    private let probe: MetalPhysicalAllocationLifetimeProbe
    private let allocationCount: Int

    init(
      probe: MetalPhysicalAllocationLifetimeProbe,
      allocationCount: Int
    ) {
      self.probe = probe
      self.allocationCount = allocationCount
      probe.acquire(allocationCount: allocationCount)
    }

    deinit {
      probe.release(allocationCount: allocationCount)
    }
  }

  struct PreparedResidentExecution {
    let controlRows: [SIMD4<Float>]
    let vectors: [SIMD4<Float>]
    let counts: [SIMD4<UInt32>]
    let allocationShape: ResidentPresentationAllocationShape
  }

  /// Nine geometry/camera/quality rows plus the tenth headlight-policy row.
  static let vectorRowCount = 10

  /// Count rows of a presented frame: volume shape, ray raster, and the
  /// presentation raster the rays are mapped onto with its history-write flag.
  static let presentationCountRowCount = 3

  /// Tenth vector row: consumer-supplied headlight policy. An absent policy
  /// encodes as (0, 1, 0, 0), which the shader treats as the historical hard
  /// shading over a one-voxel stencil.
  /// Tenth vector row: the headlight policy in x/y, the presentation history
  /// weight in z and, in w, whether the history raster already holds a
  /// presented frame of this interaction.
  nonisolated private static func presentationPolicyRow(
    _ row: SIMD4<Float>,
    quality: RenderQualityCommitment,
    history: MetalPresentationHistory?
  ) -> SIMD4<Float> {
    var policyRow = row
    policyRow.z = Float(quality.presentationHistoryWeight)
    policyRow.w = quality.presentationHistoryWeight > 0
      && history?.holdsPresentedRaster == true ? 1 : 0
    return policyRow
  }

  /// Tenth vector row of a resident presented frame: the history weight this
  /// frame blends with (the committed weight, attenuated linearly by the
  /// ray-raster displacement of the volume since the frame the history holds
  /// when a motion scale is committed, and zero under the `replace`
  /// directive) and whether the history holds a raster of this content.
  nonisolated static func presentationPolicyRow(
    _ row: SIMD4<Float>,
    request: RenderRequest,
    history: MetalPresentationHistory?,
    directive: RenderPresentationHistoryDirective
  ) throws -> SIMD4<Float> {
    var policyRow = row
    let quality = request.quality
    let presented = history?.presentedRasterGeometry(
      of: request.scene.presentationContentIdentity
    )
    var weight = quality.presentationHistoryWeight
    if directive == .replace {
      weight = 0
    } else if weight > 0,
              let scale = quality.presentationHistoryMotionScale,
              let presented {
      let displacement = try presentationMotionDisplacement(
        from: presented.camera,
        to: request.scene.camera,
        geometry: request.scene.volume.geometry,
        previousRaster: presented.rayRaster,
        currentRaster: request.rayRaster
      )
      weight *= max(0, 1 - displacement / scale)
    }
    policyRow.z = Float(weight)
    policyRow.w = weight > 0 && presented != nil ? 1 : 0
    return policyRow
  }

  /// Mean ray-raster displacement of the volume's eight corner voxel centres
  /// between two parallel cameras, in pixels of the current camera's raster.
  nonisolated static func presentationMotionDisplacement(
    from previous: ParallelRenderCamera,
    to current: ParallelRenderCamera,
    geometry: VoxelCenterGeometry,
    previousRaster: RenderViewport? = nil,
    currentRaster: RenderViewport? = nil
  ) throws -> Double {
    let dimensions = geometry.dimensions
    // Each projection initially uses its own camera's ray coordinates.
    // Convert the previous coordinates to the current endpoint-preserving
    // lattice before subtraction; otherwise a density change alone appears
    // to move every corner and discards retained history at gesture start.
    let columnScale = rasterCoordinateScale(
      from: previousRaster?.columns, to: currentRaster?.columns
    )
    let rowScale = rasterCoordinateScale(
      from: previousRaster?.rows, to: currentRaster?.rows
    )
    var total = 0.0
    for corner in 0..<8 {
      let index = try FinitePoint3D(
        x: corner & 1 == 0 ? 0 : Double(dimensions.x - 1),
        y: corner & 2 == 0 ? 0 : Double(dimensions.y - 1),
        z: corner & 4 == 0 ? 0 : Double(dimensions.z - 1)
      )
      let world = try geometry.indexToWorld.transform(index)
      let before = try rasterPosition(of: world, in: previous)
      let after = try rasterPosition(of: world, in: current)
      let dx = after.column - before.column * columnScale
      let dy = after.row - before.row * rowScale
      total += (dx * dx + dy * dy).squareRoot()
    }
    let mean = total / 8
    guard mean.isFinite else {
      throw MetalContractError.presentationHistoryUnavailable
    }
    return mean
  }

  /// A singleton axis has no endpoint span to rescale. Keep its camera's
  /// physical spacing, matching the single-ray camera convention. Calls
  /// without raster metadata preserve the historical same-lattice metric.
  nonisolated private static func rasterCoordinateScale(
    from previousCount: Int?, to currentCount: Int?
  ) -> Double {
    guard let previousCount, let currentCount,
          previousCount > 1, currentCount > 1 else { return 1 }
    return Double(currentCount - 1) / Double(previousCount - 1)
  }

  nonisolated private static func rasterPosition(
    of point: FinitePoint3D,
    in camera: ParallelRenderCamera
  ) throws -> (column: Double, row: Double) {
    let offset = try camera.nearPlaneOrigin.displacement(to: point)
    return (
      column: try offset.dot(camera.columnDirection.vector) / camera.columnSpacing,
      row: try offset.dot(camera.rowDirection.vector) / camera.rowSpacing
    )
  }

  /// True when a presented frame under `quality` writes the session history:
  /// a blended frame, a retaining commitment, or the `replace` directive.
  nonisolated static func writesPresentationHistory(
    _ quality: RenderQualityCommitment,
    directive: RenderPresentationHistoryDirective
  ) -> Bool {
    quality.presentationHistoryWeight > 0
      || quality.retainsPresentationHistory
      || directive == .replace
  }

  /// Allocates the session's history raster for a commitment that blends
  /// history; a commitment without a history weight never touches it.
  private func preparedHistoryBuffer(
    for request: RenderRequest,
    history: MetalPresentationHistory?,
    ledger: BoundedResourceLedger,
    directive: RenderPresentationHistoryDirective
  ) async throws -> (any MTLBuffer)? {
    guard Self.writesPresentationHistory(request.quality, directive: directive)
    else { return nil }
    guard let history else {
      throw MetalContractError.presentationHistoryUnavailable
    }
    return try await history.prepare(
      viewport: request.viewport, device: device, ledger: ledger
    )
  }

  /// A retained optional range cache must not prevent a later required
  /// history raster from fitting. Reclaim once, only before this operation
  /// binds ranges and while no other operation holds them for GPU use.
  private func preparedResidentHistoryBuffer(
    for request: RenderRequest,
    history: MetalPresentationHistory?,
    blockRanges: MetalResidentBlockRanges?,
    ledger: BoundedResourceLedger,
    directive: RenderPresentationHistoryDirective
  ) async throws -> (any MTLBuffer)? {
    do {
      return try await preparedHistoryBuffer(
        for: request, history: history, ledger: ledger, directive: directive
      )
    } catch MetalContractError.residentVolumeBudgetExceeded {
      guard try await blockRanges?.releaseIfSoleUser(ledger: ledger) == true else {
        throw MetalContractError.residentVolumeBudgetExceeded
      }
      return try await preparedHistoryBuffer(
        for: request, history: history, ledger: ledger, directive: directive
      )
    }
  }

  /// The session's block ranges for a resident frame: prepared (computed,
  /// allocated and reserved) from the borrowed resident samples when absent
  /// for this volume. Ranges the ledger budget cannot admit leave the frame
  /// unskipped, disclosed as such; every other refusal propagates.
  private func preparedBlockRangeBuffer(
    for request: RenderRequest,
    blockRanges: MetalResidentBlockRanges?,
    lease: MetalResidentVolumeLease,
    ledger: BoundedResourceLedger
  ) async throws -> (any MTLBuffer)? {
    guard let blockRanges else { return nil }
    guard blockRanges.canPrepareForCurrentUse(volumeIdentity: request.scene.volume.contentIdentity) else {
      return nil
    }
    do {
      return try await blockRanges.prepare(
        lease: lease,
        volumeIdentity: request.scene.volume.contentIdentity,
        dimensions: request.scene.volume.layout.dimensions,
        device: device,
        ledger: ledger
      ).buffer
    } catch MetalContractError.residentVolumeBudgetExceeded {
      return nil
    }
  }

  nonisolated private static func packedLighting(_ scene: RenderScene) -> Float {
    guard scene.lighting == .physicalGradientHeadlight else { return 0 }
    return scene.headlightPolicy?.gradientFieldFilter == .binomialSevenTap ? 2 : 1
  }

  nonisolated private static func headlightPolicyRow(
    _ policy: RenderHeadlightPolicy?,
    quality: RenderQualityCommitment
  ) -> SIMD4<Float> {
    guard let policy else { return SIMD4(0, 1, 0, 0) }
    return SIMD4(
      Float(policy.gradientConfidenceRamp),
      Float(quality.usesPreviewHeadlight
        ? policy.previewGradientStencilRadius ?? policy.gradientStencilRadius
        : policy.gradientStencilRadius),
      0,
      0
    )
  }

  struct ResidentPresentationAllocationShape {
    let volumeX: UInt32
    let volumeY: UInt32
    let volumeZ: UInt32
    let controlPointCount: UInt32
    let viewportColumns: UInt32
    let viewportRows: UInt32
    let presentationColumns: UInt32
    let presentationRows: UInt32
    let samplesPerRay: UInt32
    let controlRowCount: Int
    let vectorRowCount: Int
    let countRowCount: Int
    let outputByteCount: Int
  }

  struct ResidentPresentationParameterLayout: Equatable, Sendable {
    let controlRowsOffset: Int
    let vectorsOffset: Int
    let countsOffset: Int
    let byteCount: Int
  }

  private struct ResidentPresentationTransientBuffers {
    let parameterBuffer: any MTLBuffer
    let outputBuffer: any MTLBuffer
    let physicalAllocationLifetime: MetalTransientAllocationLifetime
  }

  struct ResidentPresentationTransientAllocationWitness: Equatable, Sendable {
    let actualAllocatedBytes: UInt64
    let liveAllocationCount: Int
    let highWaterAllocationCount: Int
    let lifetimeAllocationCount: UInt64
    let releasedLiveAllocationCount: Int
    let lifetimeReleaseCount: UInt64
    let hasAccountingViolation: Bool
  }

  private struct ResidentPresentationFacts: Sendable {
    let result: RenderResult
    let presented: RenderPresentedObservation
    let cpuEncodingDuration: RenderPolicyDuration
    let gpuRenderDuration: RenderPolicyDuration
    let gpuPresentationDuration: RenderPolicyDuration
    let transientActualAllocatedBytes: UInt64
    let residentActualAllocatedBytes: UInt64
  }

  private enum ResidentPresentationWorkDecision: Sendable {
    case presented(ResidentPresentationFacts)
    case executionSuppressed(ExecutionSuppressionReason)
    case presentationSuppressed(RenderPresentationSuppressionReason)
  }

  /// A dropped on-demand drawable must be replaced before another idle interval.
  /// The final attempt keeps the established long observation deadline.
  enum PresentationObservationAttempt {
    case initial, terminal

    var pollCount: Int { self == .initial ? 25 : 250 }
  }

  struct UnobservedPresentationAttempt: Error {
    let gpuDuration: RenderPolicyDuration
  }

  struct PresentedFrame {
    let instant: RenderPresentedInstant
    let evidence: RenderPresentationEvidence
    let gpuDuration: RenderPolicyDuration
  }

  /// Receives a drawable's on-glass instant after a scheduled-evidence frame
  /// has already returned.
  public typealias OnGlassSink = @Sendable (RenderPresentedInstant) async -> Void

  private func prepare(
    _ request: RenderRequest,
    history: MetalPresentationHistory? = nil
  ) throws -> PreparedExecution {
    let volume = request.scene.volume
    let layout = volume.layout
    let dimensions = layout.dimensions
    var samples = [Float]()
    samples.reserveCapacity(dimensions.voxelCount)
    if layout.componentCount == 1 && layout.encoding.bytesPerComponent <= 2 {
      let bytesPerValue = layout.encoding.bytesPerComponent
      let bitsStored = volume.significantBits.bitsStored
      let lowBit = UInt16(volume.significantBits.highBit + 1 - bitsStored)
      let mask = UInt16((UInt32(1) << UInt32(bitsStored)) - 1)
      let signBit = layout.encoding.isSigned ? (UInt16(1) << UInt16(bitsStored - 1)) : 0
      let signExtendOffset = Int64(1) << Int64(bitsStored)
      let littleEndian = volume.byteOrder == .littleEndian
      let xStride = layout.xStrideBytes
      let yStride = layout.yStrideBytes
      let zStride = layout.zStrideBytes
      let exclusion = volume.storedValueExclusion
      let calibration = volume.calibration
      try unsafe volume.storage.withUnsafeBytes { source in
        for z in 0..<dimensions.z {
          try Task.checkCancellation()
          let zOffset = z * zStride
          for y in 0..<dimensions.y {
            var offset = zOffset + y * yStride
            for _ in 0..<dimensions.x {
              let raw: UInt16
              if bytesPerValue == 1 {
                raw = unsafe UInt16(source[offset])
              } else {
                let first = unsafe UInt16(source[offset])
                let second = unsafe UInt16(source[offset + 1])
                raw = littleEndian ? (first | (second << 8)) : ((first << 8) | second)
              }
              let value = (raw >> lowBit) & mask
              let stored = (value & signBit == 0) ? Int64(value) : (Int64(value) - signExtendOffset)
              if exclusion.excludes(stored) {
                samples.append(MetalScalarSampleEncoding.excluded)
              } else {
                let sample = Float(try calibration.apply(to: stored))
                guard sample.isFinite else {
                  throw MetalContractError.deviceScalarConversionNotFinite
                }
                samples.append(sample)
              }
              offset += xStride
            }
          }
        }
      }
    } else {
      for z in 0..<dimensions.z {
        try Task.checkCancellation()
        for y in 0..<dimensions.y {
          for x in 0..<dimensions.x {
            if let calibrated = try volume.calibratedIncludedValue(x: x, y: y, z: z) {
              let sample = Float(calibrated)
              guard sample.isFinite else {
                throw MetalContractError.deviceScalarConversionNotFinite
              }
              if volume.layout.encoding.bytesPerComponent == 4 {
                try MetalWideScalarConversion.requireExact(calibrated, converted: sample)
              }
              samples.append(sample)
            } else {
              samples.append(MetalScalarSampleEncoding.excluded)
            }
          }
        }
      }
    }
    let filter = request.scene.headlightPolicy?.gradientFieldFilter ?? .none
    if filter != .none {
      let storedCount = try MetalGradientField.storedSampleCount(samples.count, filter: filter)
      samples.append(contentsOf: repeatElement(0, count: storedCount - samples.count))
      try unsafe samples.withUnsafeMutableBufferPointer { pointer in
        try unsafe MetalGradientField.prepare(samples: pointer, dimensions: dimensions, filter: filter)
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
    var vectors: [SIMD4<Float>] = [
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
        Self.packedLighting(request.scene),
        (volume.storedValueExclusion.lowerBound == nil ? 0 : 1)
          + (request.scene.region == nil ? 0 : 2)
          + (request.scene.clipping == nil ? 0 : 4)
          + (request.scene.masking == nil ? 0 : 8)
      ),
      Self.presentationPolicyRow(
        Self.headlightPolicyRow(request.scene.headlightPolicy, quality: request.quality),
        quality: request.quality,
        history: history
      ),
    ]
    vectors += try MetalVoxelRegion.rows(request.scene.region)
    vectors += try MetalVolumeClipping.rows(request.scene.clipping, origin: geometry.frame.origin)
    vectors += try MetalVolumeMasking.rows(request.scene.masking, origin: geometry.frame.origin)
    guard
      let x = UInt32(exactly: dimensions.x),
      let y = UInt32(exactly: dimensions.y),
      let z = UInt32(exactly: dimensions.z),
      let controls = UInt32(exactly: request.scene.transferFunction.controlPoints.count),
      let columns = UInt32(exactly: request.viewport.columns),
      let rows = UInt32(exactly: request.viewport.rows),
      let sampleCount = UInt32(exactly: request.samplesPerRay),
      let reconstructionRadius = UInt32(
        exactly: request.quality.presentationReconstructionRadius
      )
    else {
      throw MetalContractError.resourceSizeOverflow
    }
    let outputByteCount = try checkedByteCount(
      count: request.viewport.pixelCount,
      stride: MemoryLayout<SIMD4<Float>>.stride
    )
    // A transient frame presents one ray per pixel and writes the history
    // only when it blends; the ray-raster, motion and retention mappings are
    // resident-session presentation and are refused here, never ignored.
    guard request.quality.presentationRayRaster == nil,
          request.quality.presentationHistoryMotionScale == nil,
          !request.quality.retainsPresentationHistory
    else {
      throw MetalContractError.presentationMappingRequiresResidency
    }
    return PreparedExecution(
      samples: samples,
      controlRows: controlRows,
      vectors: vectors,
      counts: [
        SIMD4(x, y, z, controls),
        SIMD4(columns, rows, sampleCount, reconstructionRadius),
        SIMD4(columns, rows, request.quality.presentationHistoryWeight > 0 ? 1 : 0, 0),
      ],
      outputByteCount: outputByteCount,
      masking: request.scene.masking
    )
  }

  /// Packs a resident frame. With `blockRanges` the fourth lane of the first
  /// and fifth vector rows carry the material's transparent spans and the
  /// fourth count of the third row carries the block edge; without them the
  /// three lanes stay zero and the kernel marches every sample.
  func prepareResident(
    _ request: RenderRequest,
    history: MetalPresentationHistory? = nil,
    directive: RenderPresentationHistoryDirective = .blend,
    blockRanges: MetalResidentBlockRanges? = nil
  ) throws -> PreparedResidentExecution {
    let allocationShape = try residentPresentationAllocationShape(request)
    let blockRanges = request.scene.masking?.appearances.isEmpty == false ? nil : blockRanges
    let spans: (below: Float, above: Float) = blockRanges == nil
      ? (below: 0, above: 0)
      : Self.zeroOpacitySpans(of: request.scene.transferFunction)
    let blockEdge: UInt32
    if blockRanges == nil {
      blockEdge = 0
    } else {
      guard let edge = UInt32(exactly: MetalResidentBlockRanges.blockEdge) else {
        throw MetalContractError.resourceSizeOverflow
      }
      blockEdge = edge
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
        )
      )
    }
    let volume = request.scene.volume
    let geometry = volume.geometry
    let camera = request.scene.camera
    var volumeOriginRow = point(geometry.frame.origin)
    volumeOriginRow.w = spans.below
    var cameraOriginRow = point(camera.nearPlaneOrigin)
    cameraOriginRow.w = spans.above
    var vectors: [SIMD4<Float>] = [
      volumeOriginRow,
      vector(geometry.frame.xAxis, w: geometry.spacing.x),
      vector(geometry.frame.yAxis, w: geometry.spacing.y),
      vector(geometry.frame.zAxis, w: geometry.spacing.z),
      cameraOriginRow,
      vector(camera.columnDirection, w: camera.columnSpacing),
      vector(camera.rowDirection, w: camera.rowSpacing),
      vector(camera.viewDirection, w: camera.depth),
      SIMD4(
        Float(request.quality.sampleStepLength),
        Float(request.quality.referenceSampleLength),
        Self.packedLighting(request.scene),
        (volume.storedValueExclusion.lowerBound == nil ? 0 : 1)
          + (request.scene.region == nil ? 0 : 2)
          + (request.scene.clipping == nil ? 0 : 4)
          + (request.scene.masking == nil ? 0 : 8)
      ),
      try Self.presentationPolicyRow(
        Self.headlightPolicyRow(request.scene.headlightPolicy, quality: request.quality),
        request: request,
        history: history,
        directive: directive
      ),
    ]
    vectors += try MetalVoxelRegion.rows(request.scene.region)
    vectors += try MetalVolumeClipping.rows(request.scene.clipping, origin: geometry.frame.origin)
    vectors += try MetalVolumeMasking.rows(request.scene.masking, origin: geometry.frame.origin)
    guard
      let reconstructionRadius = UInt32(
        exactly: request.quality.presentationReconstructionRadius
      )
    else {
      throw MetalContractError.resourceSizeOverflow
    }
    return PreparedResidentExecution(
      controlRows: controlRows,
      vectors: vectors,
      counts: [
        SIMD4(
          allocationShape.volumeX,
          allocationShape.volumeY,
          allocationShape.volumeZ,
          allocationShape.controlPointCount
        ),
        SIMD4(
          allocationShape.viewportColumns,
          allocationShape.viewportRows,
          allocationShape.samplesPerRay,
          // Box radii occupy 0...4 and cannot accompany a mapped raster.
          // Codes 8 and 9 select cubic B-spline and current-frame edge-
          // preserving colour reconstruction without changing this row.
          request.quality.usesEdgePreservingReconstruction ? 9
            : request.quality.usesCubicBSplineReconstruction ? 8 : reconstructionRadius
        ),
        SIMD4(
          allocationShape.presentationColumns,
          allocationShape.presentationRows,
          Self.writesPresentationHistory(request.quality, directive: directive) ? 1 : 0,
          blockEdge
        ),
      ],
      allocationShape: allocationShape
    )
  }

  /// Scalar spans over which the material classifies to exactly zero
  /// opacity, mirroring the kernel's `classify`: `below` is the scalar of
  /// the last control point of the leading run of fully transparent points
  /// (every scalar at or below it clamps to, or interpolates between,
  /// transparent points), `above` the scalar of the first point of the
  /// trailing run. An absent run is unbounded the other way; a material
  /// transparent everywhere returns `(+inf, -inf)`.
  nonisolated static func zeroOpacitySpans(
    of transferFunction: RenderTransferFunction
  ) -> (below: Float, above: Float) {
    let points = transferFunction.controlPoints
    var leadingEnd = -1
    for (index, point) in points.enumerated() {
      guard Float(point.value.opacity) == 0 else { break }
      leadingEnd = index
    }
    if leadingEnd == points.count - 1 {
      return (below: .infinity, above: -.infinity)
    }
    var trailingStart = points.count
    for (index, point) in points.enumerated().reversed() {
      guard Float(point.value.opacity) == 0 else { break }
      trailingStart = index
    }
    return (
      below: leadingEnd >= 0 ? Float(points[leadingEnd].scalar) : -.infinity,
      above: trailingStart < points.count ? Float(points[trailingStart].scalar) : .infinity
    )
  }

  /// True when a packed resident frame carries a block edge and a material
  /// span the march can step over.
  nonisolated static func emptySpaceSkipping(_ prepared: PreparedResidentExecution) -> Bool {
    guard prepared.counts.count > 2, prepared.vectors.count > 4,
          prepared.counts[2].w > 0 else { return false }
    return prepared.vectors[0].w > -.infinity || prepared.vectors[4].w < .infinity
  }

  private func residentPresentationAllocationShape(
    _ request: RenderRequest
  ) throws -> ResidentPresentationAllocationShape {
    let dimensions = request.scene.volume.layout.dimensions
    let controlPointCount = request.scene.transferFunction.controlPoints.count
    guard
      let x = UInt32(exactly: dimensions.x),
      let y = UInt32(exactly: dimensions.y),
      let z = UInt32(exactly: dimensions.z),
      let controls = UInt32(exactly: controlPointCount),
      let columns = UInt32(exactly: request.rayRaster.columns),
      let rows = UInt32(exactly: request.rayRaster.rows),
      let presentationColumns = UInt32(exactly: request.viewport.columns),
      let presentationRows = UInt32(exactly: request.viewport.rows),
      let sampleCount = UInt32(exactly: request.samplesPerRay)
    else {
      throw MetalContractError.resourceSizeOverflow
    }
    let (controlRowCount, controlOverflow) = controlPointCount.multipliedReportingOverflow(
      by: 2
    )
    guard !controlOverflow else { throw MetalContractError.resourceSizeOverflow }
    return ResidentPresentationAllocationShape(
      volumeX: x,
      volumeY: y,
      volumeZ: z,
      controlPointCount: controls,
      viewportColumns: columns,
      viewportRows: rows,
      presentationColumns: presentationColumns,
      presentationRows: presentationRows,
      samplesPerRay: sampleCount,
      controlRowCount: controlRowCount,
      vectorRowCount: Self.vectorRowCount + (try MetalVoxelRegion.rows(request.scene.region)).count
        + (try MetalVolumeClipping.rows(request.scene.clipping, origin: request.scene.volume.geometry.frame.origin)).count
        + (try MetalVolumeMasking.rows(request.scene.masking, origin: request.scene.volume.geometry.frame.origin)).count,
      countRowCount: Self.presentationCountRowCount,
      outputByteCount: try checkedByteCount(
        count: request.rayRaster.pixelCount,
        stride: MemoryLayout<SIMD4<Float>>.stride
      )
    )
  }

  private func modeledResourceBytes(
    for prepared: PreparedExecution,
    outputOptions: MTLResourceOptions,
    perAllocationGranularityBytes: UInt64? = nil
  ) throws -> UInt64 {
    var allocations: [(length: Int, options: MTLResourceOptions)] = [
      (try checkedByteCount(
        count: prepared.samples.count,
        stride: MemoryLayout<Float>.stride
      ), .storageModeShared),
      (try checkedByteCount(
        count: prepared.controlRows.count,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ), .storageModeShared),
      (try checkedByteCount(
        count: prepared.vectors.count,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ), .storageModeShared),
      (try checkedByteCount(
        count: prepared.counts.count,
        stride: MemoryLayout<SIMD4<UInt32>>.stride
      ), .storageModeShared),
      (prepared.outputByteCount, outputOptions),
    ]
    if let masking = prepared.masking {
      allocations.append((masking.data.packedByteCount, .storageModeShared))
    }
    var total: UInt64 = 0
    for allocation in allocations {
      let modeled = device.heapBufferSizeAndAlign(
        length: allocation.length,
        options: allocation.options
      )
      guard let size = UInt64(exactly: modeled.size) else {
        throw MetalContractError.resourceSizeOverflow
      }
      let reservedSize: UInt64
      if let granularity = perAllocationGranularityBytes {
        reservedSize = try Self.roundedAllocationBytes(
          size,
          granularity: granularity
        )
      } else {
        reservedSize = size
      }
      let (next, overflow) = total.addingReportingOverflow(reservedSize)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      total = next
    }
    return total
  }

  private func modeledResidentFrameResourceBytes(
    for shape: ResidentPresentationAllocationShape,
    perAllocationGranularityBytes: UInt64
  ) throws -> UInt64 {
    let allocations: [(length: Int, options: MTLResourceOptions)] = [
      (try checkedByteCount(
        count: shape.controlRowCount,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ), .storageModeShared),
      (try checkedByteCount(
        count: shape.vectorRowCount,
        stride: MemoryLayout<SIMD4<Float>>.stride
      ), .storageModeShared),
      (try checkedByteCount(
        count: shape.countRowCount,
        stride: MemoryLayout<SIMD4<UInt32>>.stride
      ), .storageModeShared),
      (shape.outputByteCount, .storageModePrivate),
    ]
    var total: UInt64 = 0
    for allocation in allocations {
      let model = device.heapBufferSizeAndAlign(
        length: allocation.length,
        options: allocation.options
      )
      guard let size = UInt64(exactly: model.size) else {
        throw MetalContractError.resourceSizeOverflow
      }
      let reserved = try Self.roundedAllocationBytes(
        size,
        granularity: perAllocationGranularityBytes
      )
      let (next, overflow) = total.addingReportingOverflow(reserved)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      total = next
    }
    return total
  }

  nonisolated static func residentPresentationParameterLayout(
    controlRowCount: Int,
    vectorRowCount: Int,
    countRowCount: Int
  ) throws -> ResidentPresentationParameterLayout {
    let alignment = 256
    let controlByteCount = try checkedPositiveProduct(
      controlRowCount,
      MemoryLayout<SIMD4<Float>>.stride
    )
    let vectorByteCount = try checkedPositiveProduct(
      vectorRowCount,
      MemoryLayout<SIMD4<Float>>.stride
    )
    let countByteCount = try checkedPositiveProduct(
      countRowCount,
      MemoryLayout<SIMD4<UInt32>>.stride
    )
    let vectorsOffset = try alignedOffset(controlByteCount, alignment: alignment)
    let countsUnaligned = try checkedSum(vectorsOffset, vectorByteCount)
    let countsOffset = try alignedOffset(countsUnaligned, alignment: alignment)
    return ResidentPresentationParameterLayout(
      controlRowsOffset: 0,
      vectorsOffset: vectorsOffset,
      countsOffset: countsOffset,
      byteCount: try checkedSum(countsOffset, countByteCount)
    )
  }

  nonisolated private static func checkedPositiveProduct(
    _ count: Int,
    _ stride: Int
  ) throws -> Int {
    let (product, overflow) = count.multipliedReportingOverflow(by: stride)
    guard !overflow, product > 0 else {
      throw MetalContractError.resourceSizeOverflow
    }
    return product
  }

  nonisolated private static func checkedSum(_ lhs: Int, _ rhs: Int) throws -> Int {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    guard !overflow, sum > 0 else {
      throw MetalContractError.resourceSizeOverflow
    }
    return sum
  }

  nonisolated private static func alignedOffset(
    _ offset: Int,
    alignment: Int
  ) throws -> Int {
    guard offset > 0, alignment > 0 else {
      throw MetalContractError.resourceSizeOverflow
    }
    let adjustment = alignment - 1
    let adjusted = try checkedSum(offset, adjustment)
    return (adjusted / alignment) * alignment
  }

  /// Standalone private Metal buffers may consume a full VM allocation unit
  /// even when `heapBufferSizeAndAlign` reports their logical byte length.
  /// Direct presentation allocates each buffer independently, so reserve each
  /// modeled allocation independently before summing. Rounding only the final
  /// sum can under-account fragmentation and reject an otherwise admitted
  /// frame after allocation.
  nonisolated static func roundedAllocationBytes(
    _ bytes: UInt64,
    granularity: UInt64
  ) throws -> UInt64 {
    guard bytes > 0, granularity > 0 else {
      throw MetalContractError.resourceSizeOverflow
    }
    let adjustment = granularity - 1
    let (adjusted, overflow) = bytes.addingReportingOverflow(adjustment)
    guard !overflow else { throw MetalContractError.resourceSizeOverflow }
    let units = adjusted / granularity
    let (rounded, productOverflow) = units.multipliedReportingOverflow(by: granularity)
    guard !productOverflow else { throw MetalContractError.resourceSizeOverflow }
    return rounded
  }

  @unsafe
  private func makeMaskBuffer(_ masking: RenderVolumeMasking?) throws -> (any MTLBuffer)? {
    guard let masking else { return nil }
    let source = MetalVolumeMaskSource(data: masking.data)
    try source.validateValues()
    guard let buffer = device.makeBuffer(length: source.byteCount, options: .storageModeShared) else {
      throw MetalContractError.resourceAllocationFailed
    }
    try unsafe source.fill(buffer)
    return buffer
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
    let maskBuffer = try unsafe makeMaskBuffer(prepared.masking)
    let actualAllocated = try allocatedBytes([
      sampleBuffer, controlBuffer, vectorBuffer, countBuffer, outputBuffer,
    ] + (maskBuffer.map { [$0] } ?? []))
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
    // A transient frame packs no block edge; the kernel never reads slot
    // five and the count buffer stands in for the binding.
    encoder.setBuffer(countBuffer, offset: 0, index: 5)
    encoder.setBuffer(maskBuffer ?? countBuffer, offset: 0, index: 6)
    let threadWidth = max(1, min(pipeline.threadExecutionWidth, request.viewport.columns))
    let threadHeight = max(
      1,
      min(4, min(pipeline.maxTotalThreadsPerThreadgroup / threadWidth, request.viewport.rows))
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
  private func renderPreparedForPresentation(
    request: RenderRequest,
    prepared: PreparedExecution,
    permit: ResourceReservationPermit
  ) throws -> PreparedPresentationFrame {
    let started = DispatchTime.now().uptimeNanoseconds
    guard
      let sampleBuffer = unsafe makeBuffer(prepared.samples),
      let controlBuffer = unsafe makeBuffer(prepared.controlRows),
      let vectorBuffer = unsafe makeBuffer(prepared.vectors),
      let countBuffer = unsafe makeBuffer(prepared.counts),
      let outputBuffer = device.makeBuffer(
        length: prepared.outputByteCount,
        options: .storageModePrivate
      )
    else {
      throw MetalContractError.resourceAllocationFailed
    }
    let maskBuffer = try unsafe makeMaskBuffer(prepared.masking)
    let actualAllocated = try allocatedBytes([
      sampleBuffer, controlBuffer, vectorBuffer, countBuffer, outputBuffer,
    ] + (maskBuffer.map { [$0] } ?? []))
    guard actualAllocated <= permit.footprint.accountedBytes else {
      throw MetalContractError.resourceAllocationFailed
    }
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
          let encoder = commandBuffer.makeComputeCommandEncoder()
    else {
      throw MetalContractError.commandEncodingFailed
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(sampleBuffer, offset: 0, index: 0)
    encoder.setBuffer(controlBuffer, offset: 0, index: 1)
    encoder.setBuffer(vectorBuffer, offset: 0, index: 2)
    encoder.setBuffer(countBuffer, offset: 0, index: 3)
    encoder.setBuffer(outputBuffer, offset: 0, index: 4)
    // A transient frame packs no block edge; the kernel never reads slot
    // five and the count buffer stands in for the binding.
    encoder.setBuffer(countBuffer, offset: 0, index: 5)
    encoder.setBuffer(maskBuffer ?? countBuffer, offset: 0, index: 6)
    let threadWidth = max(1, min(pipeline.threadExecutionWidth, request.viewport.columns))
    let threadHeight = max(
      1,
      min(4, min(pipeline.maxTotalThreadsPerThreadgroup / threadWidth, request.viewport.rows))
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
    return PreparedPresentationFrame(
      outputBuffer: outputBuffer,
      countBuffer: countBuffer,
      vectorBuffer: vectorBuffer,
      cpuEncodingDuration: try RenderPolicyDuration(
        nanoseconds: max(1, committed - started)
      ),
      gpuRenderDuration: try gpuDuration(commandBuffer),
      actualAllocatedBytes: actualAllocated
    )
  }

  @unsafe
  private func renderResidentForPresentation(
    request: RenderRequest,
    prepared: PreparedResidentExecution,
    resident: MetalResidentVolumeLease,
    permit: ResourceReservationPermit,
    physicalLifetime: MetalPhysicalAllocationLifetimeProbe,
    blockRanges: (any MTLBuffer)? = nil,
    maskLease: MetalResidentMaskDataLease? = nil
  ) throws -> PreparedPresentationFrame {
    let filter = request.scene.headlightPolicy?.gradientFieldFilter ?? .none
    guard filter == .none || resident.useToken.handle.gradientFieldFilter == filter else {
      throw MetalContractError.residentGradientFieldMismatch
    }
    let requiredSamples = try MetalGradientField.storedSampleCount(
      request.scene.volume.layout.dimensions.voxelCount, filter: filter)
    let requiredBytes = try checkedByteCount(count: requiredSamples, stride: MemoryLayout<Float>.stride)
    guard resident.buffer.buffer.length >= requiredBytes else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    let started = DispatchTime.now().uptimeNanoseconds
    guard
      let controlBuffer = unsafe makeBuffer(prepared.controlRows),
      let vectorBuffer = unsafe makeBuffer(prepared.vectors),
      let countBuffer = unsafe makeBuffer(prepared.counts),
      let outputBuffer = device.makeBuffer(
        length: prepared.allocationShape.outputByteCount,
        options: .storageModePrivate
      )
    else {
      throw MetalContractError.resourceAllocationFailed
    }
    let actualAllocated = try allocatedBytes([
      controlBuffer, vectorBuffer, countBuffer, outputBuffer,
    ])
    guard actualAllocated <= permit.footprint.accountedBytes else {
      throw MetalContractError.resourceAllocationFailed
    }
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
          let encoder = commandBuffer.makeComputeCommandEncoder() else {
      throw MetalContractError.commandEncodingFailed
    }
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(resident.buffer.buffer, offset: 0, index: 0)
    encoder.setBuffer(controlBuffer, offset: 0, index: 1)
    encoder.setBuffer(vectorBuffer, offset: 0, index: 2)
    encoder.setBuffer(countBuffer, offset: 0, index: 3)
    encoder.setBuffer(outputBuffer, offset: 0, index: 4)
    // Without block ranges the packed edge is zero and the kernel never reads
    // slot five; the count buffer stands in so every binding is satisfied.
    encoder.setBuffer(blockRanges ?? countBuffer, offset: 0, index: 5)
    encoder.setBuffer(maskLease?.buffer.buffer ?? countBuffer, offset: 0, index: 6)
    let rayColumns = Int(prepared.allocationShape.viewportColumns)
    let rayRows = Int(prepared.allocationShape.viewportRows)
    let threadWidth = max(1, min(pipeline.threadExecutionWidth, rayColumns))
    let threadHeight = max(
      1,
      min(4, min(pipeline.maxTotalThreadsPerThreadgroup / threadWidth, rayRows))
    )
    encoder.dispatchThreads(
      MTLSize(width: rayColumns, height: rayRows, depth: 1),
      threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
    )
    encoder.endEncoding()
    let committed = DispatchTime.now().uptimeNanoseconds
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    guard commandBuffer.status == .completed else {
      throw MetalContractError.commandExecutionFailed
    }
    return PreparedPresentationFrame(
      outputBuffer: outputBuffer,
      countBuffer: countBuffer,
      vectorBuffer: vectorBuffer,
      cpuEncodingDuration: try RenderPolicyDuration(
        nanoseconds: max(1, committed - started)
      ),
      gpuRenderDuration: try gpuDuration(commandBuffer),
      actualAllocatedBytes: actualAllocated,
      retainedBuffers: [controlBuffer, vectorBuffer],
      physicalLifetime: physicalLifetime,
      trackedAllocationCount: 4
    )
  }

  @unsafe
  func present(
    frame: PreparedPresentationFrame,
    lease: MetalPresentationDrawableLease,
    observationOwner: ExecutionSessionIdentity,
    history: (any MTLBuffer)? = nil,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil,
    observationAttempt: PresentationObservationAttempt = .terminal,
    scheduled: (@Sendable () async -> Void)? = nil
  ) async throws -> PresentedFrame {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = lease.drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
          let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
    else {
      throw MetalContractError.presentationCommandEncodingFailed
    }
    switch frame.displayEncoding {
    case .linearWithSpatialDither: encoder.setRenderPipelineState(presentationPipeline)
    case .quantizedSRGB8: encoder.setRenderPipelineState(encodedSRGB8PresentationPipeline)
    }
    encoder.setFragmentBuffer(frame.outputBuffer, offset: 0, index: 0)
    encoder.setFragmentBuffer(frame.countBuffer, offset: 0, index: 1)
    encoder.setFragmentBuffer(frame.vectorBuffer, offset: 0, index: 2)
    // Without a history weight the fragment never touches slot three; the
    // output buffer stands in so every declared binding is satisfied.
    encoder.setFragmentBuffer(history ?? frame.outputBuffer, offset: 0, index: 3)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()

    let commandCallback = MetalCallbackBox<Bool>()
    let presentedCallback = MetalPresentationCallbackSignal()
    commandBuffer.addCompletedHandler { completed in
      commandCallback.record(completed.status == .completed)
    }
    #if !targetEnvironment(simulator)
      // The simulator SDK omits addPresentedHandler/presentedTime entirely
      // (TARGET_OS_SIMULATOR exclusion): simulator frames can never carry
      // on-glass evidence. The common transaction requires an explicit
      // scheduled request on that development surface.
      lease.drawable.addPresentedHandler { drawable in
        presentedCallback.record(drawable.presentedTime)
      }
    #endif
    // Schedule the drawable on the same command buffer that writes it.  A
    // CAMetalDrawable presented only after that command buffer has completed
    // can remain visibly latched by an embedded CAMetalLayer while never
    // publishing `presentedTime` or invoking its presented handler.  That
    // leaves generation one without admissible on-glass evidence and prevents
    // the resident interaction session from opening.
    #if targetEnvironment(simulator)
      guard lease.minimumPresentationDuration == nil else {
        throw RenderingContractError.invalidPresentationCapacity
      }
      commandBuffer.present(lease.drawable)
    #else
      if let minimumDuration = lease.minimumPresentationDuration {
        commandBuffer.present(lease.drawable,
          afterMinimumDuration: Double(minimumDuration.nanoseconds) / 1_000_000_000)
      } else { commandBuffer.present(lease.drawable) }
    #endif
    commandBuffer.commit()
    // Release the next initial submission only after this exact buffer committed.
    // Failure/cancellation still joins GPU completion and the enclosing frame scope.
    await scheduled?()
    guard let commandSucceeded = await commandCallback.wait() else {
      throw MetalContractError.commandExecutionFailed
    }
    guard commandSucceeded else { throw MetalContractError.commandExecutionFailed }
    if evidence == .scheduled {
      // Scheduled evidence: the completed command buffer has handed the
      // drawable to the compositor. The frame returns now so the next frame's
      // march overlaps this frame's on-glass wait; the on-glass instant
      // reaches the sink off the frame's critical path, from the drawable's
      // presented handler or, on hosts that never invoke it, from the
      // drawable's presented-time property observed in the background.
      if let onGlass {
        await presentationObservers.start(owner: observationOwner) {
          await Self.pollOnGlass(
          readCallback: { presentedCallback.recordedValue() },
          readProperty: {
            #if targetEnvironment(simulator)
              return 0
            #else
              return await MainActor.run { lease.drawable.presentedTime }
            #endif
          },
          onGlass: onGlass
          )
        }
      }
      return PresentedFrame(
        instant: try Self.presentedInstant(from: CACurrentMediaTime()),
        evidence: .scheduled,
        gpuDuration: try gpuDuration(commandBuffer)
      )
    }
    // The scheduled presentation is now eligible for display. Poll both
    // Metal's callback and timestamp property because embedded CAMetalLayer
    // hosts are not consistent about which one becomes observable first.
    // A paced two-frame lane can legitimately wait beyond the first host
    // opportunity. Only its bounded actual callback/property wait may trigger
    // retry; the legacy early opportunity shortcut remains capacity-one only.
    let opportunity = observationAttempt == .initial && lease.minimumPresentationDuration == nil
      ? lease.initialPresentationOpportunity.map { MetalPresentationAttemptClock(wait: $0) }
      : nil
    var presentedSeconds: Double?
    do {
      for _ in 0..<observationAttempt.pollCount {
        if let callbackSeconds = presentedCallback.recordedValue(),
          callbackSeconds.isFinite, callbackSeconds > 0
        {
          presentedSeconds = callbackSeconds
          break
        }
        #if !targetEnvironment(simulator)
          let propertySeconds = await MainActor.run {
            lease.drawable.presentedTime
          }
          if propertySeconds.isFinite, propertySeconds > 0 {
            presentedSeconds = propertySeconds
            break
          }
        #endif
        if opportunity?.isComplete == true { break }
        try await presentedCallback.wait(upTo: .milliseconds(8))
      }
    } catch {
      await opportunity?.finish()
      throw error
    }
    await opportunity?.finish()
    guard let seconds = presentedSeconds else {
      if observationAttempt == .initial {
        throw UnobservedPresentationAttempt(gpuDuration: try gpuDuration(commandBuffer))
      }
      throw MetalContractError.presentationTimeout
    }
    let instant = try Self.presentedInstant(from: seconds)
    return PresentedFrame(
      instant: instant,
      evidence: .onGlass,
      gpuDuration: try gpuDuration(commandBuffer)
    )
  }

  /// Delivers a scheduled frame's on-glass instant to `onGlass` exactly once,
  /// from the presented handler when the host invokes it or otherwise from
  /// the drawable's presented-time property, polled off the critical path.
  @discardableResult
  static func observeOnGlass(
    readCallback: @escaping @Sendable () -> Double?,
    readProperty: @escaping @Sendable () async -> Double,
    onGlass: @escaping OnGlassSink,
    attempts: Int = 250,
    interval: Duration = .milliseconds(8)
  ) -> Task<Void, Never> {
    Task {
      await pollOnGlass(readCallback: readCallback, readProperty: readProperty,
        onGlass: onGlass, attempts: attempts, interval: interval)
    }
  }

  nonisolated static func pollOnGlass(
    readCallback: @Sendable () -> Double?,
    readProperty: @Sendable () async -> Double,
    onGlass: OnGlassSink,
    attempts: Int = 250,
    interval: Duration = .milliseconds(8)
  ) async {
    for _ in 0..<max(0, attempts) {
      guard !Task.isCancelled else { return }
      if let seconds = readCallback(), seconds.isFinite, seconds > 0,
        let instant = try? Self.presentedInstant(from: seconds) {
        guard !Task.isCancelled else { return }
        await onGlass(instant)
        return
      }
      let propertySeconds = await readProperty()
      guard !Task.isCancelled else { return }
      if propertySeconds.isFinite, propertySeconds > 0,
        let instant = try? Self.presentedInstant(from: propertySeconds) {
        await onGlass(instant)
        return
      }
      do { try await Task.sleep(for: interval) } catch { return }
    }
  }

  func gpuDuration(_ commandBuffer: any MTLCommandBuffer) throws
    -> RenderPolicyDuration
  {
    let nanoseconds = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
      * 1_000_000_000
    guard nanoseconds.isFinite, nanoseconds > 0, nanoseconds < Double(UInt64.max) else {
      throw MetalContractError.gpuTimingUnavailable
    }
    return try RenderPolicyDuration(
      nanoseconds: max(1, UInt64(nanoseconds.rounded(.toNearestOrEven)))
    )
  }

  nonisolated private static func presentedInstant(from seconds: Double) throws
    -> RenderPresentedInstant
  {
    let nanoseconds = seconds * 1_000_000_000
    guard seconds.isFinite, seconds > 0,
          nanoseconds.isFinite, nanoseconds < Double(UInt64.max)
    else {
      throw MetalContractError.presentedTimeUnavailable
    }
    return RenderPresentedInstant(
      nanoseconds: max(1, UInt64(nanoseconds.rounded(.toNearestOrEven)))
    )
  }

  @unsafe
  private func makeResidentPresentationTransientBuffers(
    parameterByteCount: Int,
    outputByteCount: Int,
    physicalLifetime: MetalPhysicalAllocationLifetimeProbe
  ) throws -> ResidentPresentationTransientBuffers {
    guard parameterByteCount > 0, outputByteCount > 0,
          let parameterBuffer = device.makeBuffer(
            length: parameterByteCount,
            options: .storageModeShared
          ),
          let outputBuffer = device.makeBuffer(
            length: outputByteCount,
            options: .storageModePrivate
          ) else {
      throw MetalContractError.resourceAllocationFailed
    }
    return ResidentPresentationTransientBuffers(
      parameterBuffer: parameterBuffer,
      outputBuffer: outputBuffer,
      physicalAllocationLifetime: MetalTransientAllocationLifetime(
        probe: physicalLifetime,
        allocationCount: 2
      )
    )
  }

  @unsafe
  func residentPresentationTransientAllocationWitness(
    parameterByteCount: Int,
    outputByteCount: Int
  ) throws -> ResidentPresentationTransientAllocationWitness {
    let probe = MetalPhysicalAllocationLifetimeProbe()
    let observed = try autoreleasepool {
      let buffers = try unsafe makeResidentPresentationTransientBuffers(
        parameterByteCount: parameterByteCount,
        outputByteCount: outputByteCount,
        physicalLifetime: probe
      )
      return (
        actualAllocatedBytes: try allocatedBytes([
          buffers.parameterBuffer, buffers.outputBuffer,
        ]),
        lifetime: probe.snapshot()
      )
    }
    let released = probe.snapshot()
    return ResidentPresentationTransientAllocationWitness(
      actualAllocatedBytes: observed.actualAllocatedBytes,
      liveAllocationCount: observed.lifetime.liveAllocationCount,
      highWaterAllocationCount: observed.lifetime.highWaterAllocationCount,
      lifetimeAllocationCount: observed.lifetime.lifetimeAllocationCount,
      releasedLiveAllocationCount: released.liveAllocationCount,
      lifetimeReleaseCount: released.lifetimeReleaseCount,
      hasAccountingViolation: observed.lifetime.hasAccountingViolation
        || released.hasAccountingViolation
    )
  }

  @unsafe
  nonisolated static func copyResidentPresentationParameters(
    controlRows: [SIMD4<Float>],
    vectors: [SIMD4<Float>],
    counts: [SIMD4<UInt32>],
    to buffer: any MTLBuffer,
    layout: ResidentPresentationParameterLayout
  ) throws {
    try unsafe copy(
      controlRows,
      to: buffer,
      offset: layout.controlRowsOffset
    )
    try unsafe copy(
      vectors,
      to: buffer,
      offset: layout.vectorsOffset
    )
    try unsafe copy(
      counts,
      to: buffer,
      offset: layout.countsOffset
    )
  }

  @unsafe
  nonisolated private static func copy<Element>(
    _ values: [Element],
    to buffer: any MTLBuffer,
    offset: Int
  ) throws {
    let byteCount = try Self.checkedPositiveProduct(
      values.count,
      MemoryLayout<Element>.stride
    )
    let (endOffset, overflow) = offset.addingReportingOverflow(byteCount)
    guard !overflow, offset >= 0, endOffset <= buffer.length else {
      throw MetalContractError.resourceSizeOverflow
    }
    let copied = unsafe values.withUnsafeBytes { bytes -> Bool in
      guard let source = bytes.baseAddress, bytes.count == byteCount else {
        return false
      }
      unsafe buffer.contents().advanced(by: offset).copyMemory(
        from: source,
        byteCount: byteCount
      )
      return true
    }
    guard copied else {
      throw MetalContractError.resourceAllocationFailed
    }
  }

  @unsafe
  func makeBuffer<Element>(_ values: [Element]) -> (any MTLBuffer)? {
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
  func outputPixels(
    buffer: any MTLBuffer,
    count: Int
  ) throws -> [SIMD4<Float>] {
    let pointer = unsafe buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }

  func binary64Bytes(_ pixels: [SIMD4<Float>]) throws -> [UInt8] {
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

  func allocatedBytes(_ buffers: [any MTLBuffer]) throws -> UInt64 {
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
