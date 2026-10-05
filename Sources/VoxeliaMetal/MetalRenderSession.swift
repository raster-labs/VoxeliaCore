// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public enum MetalRenderSessionState: String, Hashable, Sendable {
  case open
  case closing
  case closed
}

public struct MetalRenderSessionTimingObservation: Hashable, Sendable {
  public let generation: ExecutionGeneration
  public let mode: RenderPolicyMode
  public let totalDuration: RenderPolicyDuration
  public let presentedInstant: RenderPresentedInstant
  public let evidence: RenderPresentationEvidence
}

/// An on-glass instant delivered after a scheduled-evidence frame returned.
public struct MetalRenderSessionOnGlassObservation: Hashable, Sendable {
  public let generation: ExecutionGeneration
  public let instant: RenderPresentedInstant
}

public struct MetalRenderSessionFrameObservation: Sendable {
  public let mode: RenderPolicyMode
  public let timing: MetalRenderSessionTimingObservation
  public let presentation: MetalResidentDirectPresentationObservation
}

public enum MetalRenderSessionFrameDecision: Sendable {
  case presented(MetalRenderSessionFrameObservation)
  case executionSuppressed(ExecutionSuppressionReason)
  case presentationSuppressed(RenderPresentationSuppressionReason)
}

/// Exact, payload-free resource facts for the captured initial resident-volume
/// presentation request. The combined Core-ledger peak preserves the two
/// independently rounded buffer reservations; pipelines, drawables, and other
/// process or device memory are outside this value.
public struct MetalResidentWorkloadPreflight: Hashable, Sendable {
  public let requestIdentity: VoxeliaDigest
  public let residentVolume: ResourceFootprint
  public let transientFrame: ResourceFootprint
  public let combinedPeakRequestedBytes: UInt64
  public let combinedPeakAccountedBytes: UInt64

  fileprivate init(
    requestIdentity: VoxeliaDigest,
    residentVolume: ResourceFootprint,
    transientFrame: ResourceFootprint
  ) throws {
    self.requestIdentity = requestIdentity
    self.residentVolume = residentVolume
    self.transientFrame = transientFrame
    let (requested, requestedOverflow) = residentVolume.requestedBytes.addingReportingOverflow(
      transientFrame.requestedBytes
    )
    let (accounted, accountedOverflow) = residentVolume.accountedBytes.addingReportingOverflow(
      transientFrame.accountedBytes
    )
    guard !requestedOverflow, !accountedOverflow else {
      throw MetalContractError.resourceSizeOverflow
    }
    combinedPeakRequestedBytes = requested
    combinedPeakAccountedBytes = accounted
  }
}

/// A bounded, payload-free view of session lifecycle, pacing, presentation,
/// residency, and resource facts.
public struct MetalRenderSessionSnapshot: Sendable {
  public let sessionIdentity: ExecutionSessionIdentity
  public let state: MetalRenderSessionState
  public let target: RenderPresentationTargetDescriptor
  public let inFlightOperationCount: Int
  public let submittedFrameTotal: UInt64
  public let presentedFrameTotal: UInt64
  public let suppressedFrameTotal: UInt64
  /// Failures after a frame received an execution ticket. Policy, request,
  /// missing-residency, and closed-session refusals occur before submission.
  public let failedSubmittedFrameTotal: UInt64
  public let retainedTimingObservations: [MetalRenderSessionTimingObservation]
  public let pacingEstimator: ModeSeparatedRenderEstimator
  public let policy: RenderPolicySnapshot
  public let execution: LatestWinsExecutionSnapshot
  public let presentation: RenderPresentationSnapshot
  /// Whole-context resource accounting; other viewports may still own allocations.
  public let resources: ResourceLedgerSnapshot
  public let presentationObservers: MetalPresentationObserverSnapshot
  public let residency: MetalVolumeResidencySnapshot
}

/// Core-owned direct-presentation facade for one target, backed by a shared
/// context or an implicitly owned standalone context. Product gesture recognition, workflow, and domain meaning
/// remain outside this type.
@MainActor
public final class MetalRenderSession {
  public nonisolated let sessionIdentity: ExecutionSessionIdentity

  private let context: MetalRenderContext
  private let closesContext: Bool
  private let target: MetalLayerPresentationTarget
  private let executor: MetalVolumeExecutor
  private let executionGate: LatestWinsExecutionGate
  private let presentationAuthority: RenderPresentationAuthority
  private let ledger: BoundedResourceLedger
  private let residency: MetalVolumeResidency
  private let history: MetalPresentationHistory
  private let blockRanges: MetalResidentBlockRanges
  private let timingCapacity: Int
  private var policy: RenderPolicy
  private var pacingEstimator = ModeSeparatedRenderEstimator()
  private var currentResidentVolume: MetalResidentVolumeHandle?
  private var state: MetalRenderSessionState = .open
  private var inFlightOperationCount = 0
  private var drainWaiters: [CheckedContinuation<Void, Never>] = []
  private var closeWaiters: [
    CheckedContinuation<Result<Void, MetalContractError>, Never>
  ] = []
  private var terminalCloseResult: Result<Void, MetalContractError>?
  private var timingObservations: [MetalRenderSessionTimingObservation] = []
  private var onGlassObservations: [MetalRenderSessionOnGlassObservation] = []
  private var submittedFrameTotal: UInt64 = 0
  private var presentedFrameTotal: UInt64 = 0
  private var suppressedFrameTotal: UInt64 = 0
  private var failedSubmittedFrameTotal: UInt64 = 0
  #if DEBUG
    package var residentPreflightValidated: (@MainActor @Sendable () async -> Void)?
  #endif

  public convenience init(
    target: MetalLayerPresentationTarget,
    sessionIdentity: ExecutionSessionIdentity,
    residencyIdentity: MetalVolumeResidencyIdentity,
    ledgerIdentity: ResourceLedgerIdentity,
    resourceBudget: ResourceBudget,
    presentationAuthorityIdentity: RenderPresentationAuthorityIdentity,
    policyConfiguration: RenderPolicyConfiguration,
    observationCapacity: Int = 64
  ) async throws {
    let context = try await MetalRenderContext(residencyIdentity: residencyIdentity,
      ledgerIdentity: ledgerIdentity, resourceBudget: resourceBudget)
    try self.init(context: context, closesContext: true, target: target,
      sessionIdentity: sessionIdentity, presentationAuthorityIdentity: presentationAuthorityIdentity,
      policyConfiguration: policyConfiguration, observationCapacity: observationCapacity)
  }

  init(
    context: MetalRenderContext, closesContext: Bool,
    target: MetalLayerPresentationTarget, sessionIdentity: ExecutionSessionIdentity,
    presentationAuthorityIdentity: RenderPresentationAuthorityIdentity,
    policyConfiguration: RenderPolicyConfiguration, observationCapacity: Int
  ) throws {
    guard target.deviceRegistryID == context.deviceRegistryID else {
      throw MetalContractError.residentVolumeDeviceMismatch
    }
    self.context = context
    self.closesContext = closesContext
    let descriptor = target.descriptor
    let executionGate = LatestWinsExecutionGate(sessionIdentity: sessionIdentity)
    let presentationAuthority = try RenderPresentationAuthority(
      authorityIdentity: presentationAuthorityIdentity,
      surfaceIdentity: descriptor.surfaceIdentity,
      sessionIdentity: sessionIdentity,
      capacity: observationCapacity,
      maximumInFlightPresentations: target.maximumInFlightPresentations
    )
    self.target = target
    self.executor = context.executor
    self.executionGate = executionGate
    self.presentationAuthority = presentationAuthority
    self.ledger = context.ledger
    self.residency = context.residency
    self.sessionIdentity = sessionIdentity
    history = MetalPresentationHistory(
      reservationIdentity: try Self.historyReservationIdentity(sessionIdentity)
    )
    blockRanges = MetalResidentBlockRanges(
      reservationIdentity: try Self.blockRangeReservationIdentity(sessionIdentity)
    )
    timingCapacity = observationCapacity
    policy = RenderPolicy(configuration: policyConfiguration)
    try context.register(self, target: target)
  }

  /// The session's presentation history raster: allocated and ledger-accounted
  /// only while a frame writes it (a committed history weight, a retaining
  /// commitment or the `replace` directive), emptied at every resize and at
  /// every interaction begin under a commitment that does not retain it, and
  /// released at close.
  public var presentationHistory: MetalPresentationHistory { history }

  /// The session's resident block ranges: computed from the resident samples
  /// at the first resident presentation of a volume, ledger-accounted while
  /// allocated, outside the resident volume footprint and the preflight,
  /// released whenever the resident volume is evicted or replaced and at
  /// close. The resident march steps over blocks that cannot classify to any
  /// opacity; its output is byte-identical to the unskipped march.
  public var residentBlockRanges: MetalResidentBlockRanges { blockRanges }

  private static func historyReservationIdentity(
    _ sessionIdentity: ExecutionSessionIdentity
  ) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(
      opaqueIdentity: VoxeliaOpaqueIdentity(
        domain: try VoxeliaDigestDomain("voxelia.metal.render-session-history.v1"),
        canonicalPayload: sessionIdentity.digest.bytes
      )
    )
  }

  private static func blockRangeReservationIdentity(
    _ sessionIdentity: ExecutionSessionIdentity
  ) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(
      opaqueIdentity: VoxeliaOpaqueIdentity(
        domain: try VoxeliaDigestDomain("voxelia.metal.render-session-block-ranges.v1"),
        canonicalPayload: sessionIdentity.digest.bytes
      )
    )
  }

  /// Releases block ranges that were computed from a volume other than the
  /// resident one (after an eviction or a replacement) so a stale set is
  /// never bound to another volume. Called after the residency has finished
  /// every use of the previous volume.
  private func releaseBlockRanges(unless volumeIdentity: VoxeliaDigest? = nil) async throws {
    guard let prepared = blockRanges.preparedVolumeIdentity else { return }
    if let volumeIdentity, prepared == volumeIdentity { return }
    try await blockRanges.release(ledger: ledger)
  }

  /// Publish the original scalar field and the explicitly selected lighting
  /// field. Pass the same filter used by the admitted scene; a later scene
  /// requiring an unprepared field refuses rather than changing its lighting.
  public func publish(
    _ volume: NativeScalarVolume,
    replacementPolicy: MetalResidentVolumeReplacementPolicy = .refuseExisting,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> MetalResidentVolumeHandle {
    try beginOperation()
    defer { finishOperation() }
    guard closesContext else { throw MetalContractError.renderContextOwnsSources }
    let handle: MetalResidentVolumeHandle
    do {
      handle = try await publishReclaimingOptionalRanges(
        volume,
        replacementPolicy: replacementPolicy,
        gradientFieldFilter: gradientFieldFilter
      )
    } catch {
      if replacementPolicy == .replaceExisting,
         (await residency.snapshot()).state != .resident {
        currentResidentVolume = nil
        try? await releaseBlockRanges()
      }
      throw error
    }
    guard state == .open else {
      _ = try? await residency.clear(handle)
      throw MetalContractError.residentVolumeSessionClosed
    }
    // A replacement has evicted the previous volume; its ranges go with it
    // before the new handle is published to submissions.
    try await releaseBlockRanges(unless: volume.contentIdentity)
    currentResidentVolume = handle
    return handle
  }

  /// Select a context-owned volume without a second upload. This handle is a
  /// binding, not a retained ownership lease; execution revalidates eviction,
  /// source identity and lighting admission for each frame.
  public func selectResidentVolume(_ handle: MetalResidentVolumeHandle) throws {
    try requireOpen()
    guard handle.residencyIdentity == residency.residencyIdentity,
      handle.deviceRegistryID == executor.deviceRegistryID
    else { throw MetalContractError.residentVolumeForeignHandle }
    currentResidentVolume = handle
    history.reset()
  }

  /// Residency completes eviction before allocating a replacement. Only at
  /// that completed boundary may an old optional cache be reclaimed to
  /// recover allocation capacity; an in-flight volume use has already drained.
  private func publishReclaimingOptionalRanges(
    _ volume: NativeScalarVolume,
    replacementPolicy: MetalResidentVolumeReplacementPolicy,
    gradientFieldFilter: RenderGradientFieldFilter
  ) async throws -> MetalResidentVolumeHandle {
    do {
      return try await residency.publish(volume, replacementPolicy: replacementPolicy,
                                         gradientFieldFilter: gradientFieldFilter)
    } catch MetalContractError.residentVolumeBudgetExceeded {
      guard replacementPolicy == .replaceExisting,
            (await residency.snapshot()).state == .empty,
            blockRanges.isAllocated else {
        throw MetalContractError.residentVolumeBudgetExceeded
      }
      try await releaseBlockRanges()
      return try await residency.publish(volume, replacementPolicy: replacementPolicy,
                                         gradientFieldFilter: gradientFieldFilter)
    }
  }

  /// Returns the exact device-specific resident-volume footprint before an
  /// initial publication. This performs validation and budget admission only;
  /// it creates no Metal allocation, reservation, handle, or payload copy.
  public func preflightResidentVolume(
    _ volume: NativeScalarVolume,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> ResourceFootprint {
    try beginOperation()
    defer { finishOperation() }
    guard currentResidentVolume == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    guard let footprint = try await residency.preflight(volume, gradientFieldFilter: gradientFieldFilter).first else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    try Task.checkCancellation()
    try requireOpen()
    return footprint
  }

  /// Returns point-in-time, non-reserving resource admission for the captured
  /// request identity selected by session policy, target viewport, scene, and
  /// mode. It predicts a sequential publish and submit only while those inputs
  /// remain unchanged; concurrent mutation creates a different request. No
  /// capacity ownership is created. An explicit resident filter may prepare
  /// lighting needed by a later scene without changing this scene's pixels.
  /// It must also satisfy the current scene's lighting requirement.
  public func preflightInitialResidentPresentation(
    scene: RenderScene,
    mode: RenderPolicyMode,
    residentGradientFieldFilter: RenderGradientFieldFilter? = nil
  ) async throws -> MetalResidentWorkloadPreflight {
    try beginOperation()
    defer { finishOperation() }
    guard currentResidentVolume == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    let sceneFilter = scene.headlightPolicy?.gradientFieldFilter ?? .none
    let residentFilter = residentGradientFieldFilter ?? sceneFilter
    guard sceneFilter == .none || sceneFilter == residentFilter else {
      throw MetalContractError.residentGradientFieldMismatch
    }
    let request = try presentationRequest(scene: scene, mode: mode)
    let transientRequestedBytes = try await executor.modeledResidentPresentationRequestedBytes(
      request: request,
      perAllocationGranularityBytes: ledger.budget.allocationGranularityBytes
    )
    try Task.checkCancellation()
    let footprints = try await residency.preflight(
      scene.volume,
      additionalRequestedBytes: transientRequestedBytes,
      gradientFieldFilter: residentFilter
    )
    guard footprints.count == 2 else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    try Task.checkCancellation()
    try requireOpen()
    guard currentResidentVolume == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    return try MetalResidentWorkloadPreflight(
      requestIdentity: request.contentIdentity,
      residentVolume: footprints[0],
      transientFrame: footprints[1]
    )
  }

  /// Validates the current resident binding and exact policy/target request,
  /// then admits its transient-frame footprint against the current ledger.
  /// This is non-reserving and creates no allocation, use token, execution ticket,
  /// drawable or presentation. It does not evict optional caches or predict future
  /// history/cache allocations. Submission revalidates and owns actual resources.
  public func preflightResidentPresentation(
    scene: RenderScene, mode: RenderPolicyMode,
    residentMaskData: MetalResidentMaskDataHandle? = nil
  ) async throws -> MetalResidentPresentationPreflight {
    try beginOperation()
    defer { finishOperation() }
    guard let resident = currentResidentVolume else { throw MetalContractError.residentVolumeMissing }
    let request = try presentationRequest(scene: scene, mode: mode)
    try await residency.validateResidentPresentationResources(volume: resident, mask: residentMaskData,
      request: request, expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    let requestedBytes = try await executor.modeledResidentPresentationRequestedBytes(request: request,
      perAllocationGranularityBytes: ledger.budget.allocationGranularityBytes)
    let footprints: [ResourceFootprint]
    do {
      footprints = try await ledger.preflight(requestedBytes: [requestedBytes])
    } catch StorageContractError.resourceBudgetExceeded {
      throw MetalContractError.residentVolumeBudgetExceeded
    } catch StorageContractError.resourceAccountingOverflow,
      StorageContractError.resourceFootprintOverflow, StorageContractError.invalidResourceFootprint {
      throw MetalContractError.resourceSizeOverflow
    }
    #if DEBUG
      await residentPreflightValidated?()
    #endif
    try Task.checkCancellation()
    try requireOpen()
    guard currentResidentVolume == resident else { throw MetalContractError.residentVolumeContentMismatch }
    guard try presentationRequest(scene: scene, mode: mode).contentIdentity == request.contentIdentity else {
      throw MetalContractError.presentationTargetDescriptorMismatch
    }
    try await residency.validateResidentPresentationResources(volume: resident, mask: residentMaskData,
      request: request, expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity)
    // The actor hop above permits target/policy/selection changes too.
    try Task.checkCancellation()
    try requireOpen()
    guard currentResidentVolume == resident else { throw MetalContractError.residentVolumeContentMismatch }
    guard try presentationRequest(scene: scene, mode: mode).contentIdentity == request.contentIdentity,
      let footprint = footprints.first, footprints.count == 1 else {
      throw MetalContractError.presentationTargetDescriptorMismatch
    }
    return .init(requestIdentity: request.contentIdentity, transientFrame: footprint)
  }

  public func clearResidentVolume() async throws -> MetalVolumeEvictionObservation {
    try beginOperation()
    defer { finishOperation() }
    guard closesContext else { throw MetalContractError.renderContextOwnsSources }
    guard let handle = currentResidentVolume else {
      throw MetalContractError.residentVolumeMissing
    }
    let observation = try await residency.clear(handle)
    if currentResidentVolume == handle { currentResidentVolume = nil }
    try await releaseBlockRanges()
    return observation
  }

  public func handleMemoryPressure() async throws -> MetalVolumeEvictionObservation? {
    try beginOperation()
    defer { finishOperation() }
    guard closesContext else { throw MetalContractError.renderContextOwnsSources }
    let handleBeforeEviction = currentResidentVolume
    let observation = try await residency.evictForMemoryPressure()
    if observation != nil, currentResidentVolume == handleBeforeEviction {
      currentResidentVolume = nil
    }
    if observation != nil {
      try await releaseBlockRanges()
    }
    return observation
  }

  public func resize(to viewport: RenderViewport) throws {
    try requireOpen()
    try target.resize(to: viewport)
    // A resized raster never blends into a history of another size; the
    // next blended frame re-allocates and starts a new accumulation.
    history.reset()
  }

  public func beginInteraction(
    _ identity: RenderPolicyInteractionIdentity
  ) throws -> RenderPolicyCommitment {
    try requireOpen()
    let commitment = try policy.beginInteraction(identity)
    // An interaction under a commitment that does not retain the history
    // starts its own accumulation: no frame of a previous interaction is
    // blended into it. A retaining commitment continues from the raster the
    // history holds (the settled frame that retained it, or the last blended
    // frame); a resize still starts afresh.
    if !commitment.quality.retainsPresentationHistory {
      history.reset()
    }
    return commitment
  }

  public func concludeInteraction(
    _ identity: RenderPolicyInteractionIdentity
  ) throws -> RenderPolicyConclusion {
    try requireOpen()
    return try policy.concludeInteraction(identity)
  }

  @discardableResult
  public func cancelCurrentFrame() async throws -> ExecutionCancellation? {
    try requireOpen()
    return await executionGate.cancelCurrent()
  }

  /// Presentation evidence can be selected explicitly for surface warmup or
  /// a platform without drawable timestamps. With no override, interactive
  /// work follows the configured policy and settled work requires on-glass
  /// evidence. A scheduled result never proves that the frame was displayed.
  public func submit(
    scene: RenderScene,
    mode: RenderPolicyMode,
    historyDirective: RenderPresentationHistoryDirective = .blend,
    presentationEvidence: RenderPresentationEvidence? = nil,
    residentMaskData: MetalResidentMaskDataHandle? = nil
  ) async throws -> MetalRenderSessionFrameDecision {
    try beginOperation()
    defer { finishOperation() }
    guard let residentVolume = currentResidentVolume else {
      throw MetalContractError.residentVolumeMissing
    }
    let (request, commitment) = try presentationRequestAndCommitment(
      scene: scene,
      mode: mode
    )
    let ticket = try await executionGate.submit(
      workloadIdentity: request.contentIdentity
    )
    increment(&submittedFrameTotal)
    do {
      let scheduled = try ScheduledRenderRequest(ticket: ticket, request: request)
      let reservationIdentity = try frameReservationIdentity(
        ticket: ticket,
        requestIdentity: request.contentIdentity
      )
      // The result records only the requested evidence. Scheduled work may
      // later produce a separate actual timestamp bound to this generation.
      let evidence: RenderPresentationEvidence =
        presentationEvidence
        ?? (mode == .interactive ? policy.configuration.interactivePresentationEvidence : .onGlass)
      let generation = ticket.generation
      let onGlass: MetalVolumeExecutor.OnGlassSink? = evidence == .scheduled
        ? { @Sendable [weak self] instant in
          await self?.recordOnGlass(generation: generation, instant: instant)
        }
        : nil
      let decision = try await executor.executeResidentPresentation(
        scheduled: scheduled,
        residentVolume: residentVolume,
        residency: residency,
        executionGate: executionGate,
        presentationAuthority: presentationAuthority,
        target: target,
        ledger: ledger,
        reservationIdentity: reservationIdentity,
        history: history,
        blockRanges: blockRanges,
        evidence: evidence,
        onGlass: onGlass,
        historyDirective: historyDirective,
        residentMaskData: residentMaskData
      )
      switch decision {
      case .executionSuppressed(let reason):
        increment(&suppressedFrameTotal)
        return .executionSuppressed(reason)
      case .presentationSuppressed(let reason):
        increment(&suppressedFrameTotal)
        return .presentationSuppressed(reason)
      case .presented(let observation):
        let duration = try totalDuration(observation)
        switch mode {
        case .interactive:
          pacingEstimator.recordInteractive(duration)
          if let commitment,
             policy.snapshot().activeCommitment == commitment {
            _ = try policy.recordInteractive(duration, for: commitment)
          }
        case .settled:
          pacingEstimator.recordSettled(duration)
          if policy.snapshot().activeCommitment == nil {
            _ = try policy.recordSettled(duration)
          }
        }
        let timing = MetalRenderSessionTimingObservation(
          generation: ticket.generation,
          mode: mode,
          totalDuration: duration,
          presentedInstant: observation.presented.presentedInstant,
          evidence: observation.presented.evidence
        )
        timingObservations.append(timing)
        if timingObservations.count > timingCapacity {
          timingObservations.removeFirst()
        }
        increment(&presentedFrameTotal)
        return .presented(
          MetalRenderSessionFrameObservation(
            mode: mode,
            timing: timing,
            presentation: observation
          )
        )
      }
    } catch {
      increment(&failedSubmittedFrameTotal)
      throw error
    }
  }

  /// Present an explicit plane/reformat request through this viewport's
  /// existing admission and drawable transaction. Numerical quality and medical
  /// planning belong to the supplied request; no volume scene is manufactured.
  public func submit(plane: ScalarPlaneRenderRequest, residentField: MetalResidentScalarFieldHandle,
    maximumSampleCount: UInt64, presentationEvidence: RenderPresentationEvidence = .onGlass,
    residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil) async throws -> MetalScalarPlaneDirectPresentationDecision {
    try await submit(raster: plane.rasterRequest, residentField: residentField,
      maximumSampleCount: maximumSampleCount, presentationEvidence: presentationEvidence, residentMaskData: residentMaskData,
      residentScalarOverlayData: residentScalarOverlayData)
  }

  public func submit(
    raster: ScalarRasterRenderRequest,
    residentField: MetalResidentScalarFieldHandle,
    maximumSampleCount: UInt64,
    presentationEvidence: RenderPresentationEvidence = .onGlass, residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneDirectPresentationDecision {
    try beginOperation()
    defer { finishOperation() }
    guard raster.viewport == target.descriptor.viewport else {
      throw MetalContractError.presentationTargetDescriptorMismatch
    }
    history.reset()
    let ticket = try await executionGate.submit(workloadIdentity: raster.contentIdentity)
    increment(&submittedFrameTotal)
    do {
      let generation = ticket.generation
      let onGlass: MetalVolumeExecutor.OnGlassSink? = presentationEvidence == .scheduled
        ? { @Sendable [weak self] instant in
          await self?.recordOnGlass(generation: generation, instant: instant)
        } : nil
      let result = try await executor.executeResidentScalarRasterPresentationFloat32(
        scheduled: .init(ticket: ticket, request: raster), residentField: residentField,
        residency: residency, maximumSampleCount: maximumSampleCount,
        executionGate: executionGate, presentationAuthority: presentationAuthority,
        target: target, ledger: ledger,
        reservationIdentity: frameReservationIdentity(ticket: ticket, requestIdentity: raster.contentIdentity),
        evidence: presentationEvidence, onGlass: onGlass, residentMaskData: residentMaskData,
        residentScalarOverlayData: residentScalarOverlayData)
      switch result {
      case .presented: increment(&presentedFrameTotal)
      case .executionSuppressed, .presentationSuppressed: increment(&suppressedFrameTotal)
      }
      return result
    } catch {
      increment(&failedSubmittedFrameTotal)
      throw error
    }
  }

  /// On-glass instants of scheduled-evidence frames, newest last, bounded by
  /// the observation capacity.
  public func onGlassObservationsSnapshot() -> [MetalRenderSessionOnGlassObservation] {
    onGlassObservations
  }

  private func recordOnGlass(generation: ExecutionGeneration, instant: RenderPresentedInstant) {
    guard state == .open else { return }
    onGlassObservations.append(
      MetalRenderSessionOnGlassObservation(generation: generation, instant: instant)
    )
    if onGlassObservations.count > timingCapacity {
      onGlassObservations.removeFirst()
    }
  }

  private func presentationRequest(
    scene: RenderScene,
    mode: RenderPolicyMode
  ) throws -> RenderRequest {
    try presentationRequestAndCommitment(scene: scene, mode: mode).request
  }

  private func presentationRequestAndCommitment(
    scene: RenderScene,
    mode: RenderPolicyMode
  ) throws -> (request: RenderRequest, commitment: RenderPolicyCommitment?) {
    let policySnapshot = policy.snapshot()
    let commitment: RenderPolicyCommitment?
    let quality: RenderQualityCommitment
    switch mode {
    case .interactive:
      guard let active = policySnapshot.activeCommitment else {
        throw RenderingContractError.policyInteractionNotActive
      }
      commitment = active
      quality = active.quality
    case .settled:
      guard policySnapshot.activeCommitment == nil else {
        throw RenderingContractError.settledObservationDuringInteraction
      }
      commitment = nil
      quality = policy.configuration.settledQuality
        ?? policy.configuration.qualityRungs[policySnapshot.nextRungIndex]
    }
    let descriptor = target.descriptor
    return (
      try RenderRequest(
        scene: scene,
        viewport: descriptor.viewport,
        quality: quality,
        outputProfile: .displayPremultipliedRGBA8,
        outputIntent: .presentationOnly
      ),
      commitment
    )
  }

  /// Stops admission, cancels the latest generation, drains every in-flight
  /// operation and late observer, invalidates the target, and releases view
  /// caches. A standalone session also closes its implicitly owned context.
  @discardableResult
  public func closeAndDrain() async throws -> MetalRenderSessionSnapshot {
    switch state {
    case .closed:
      if case .failure(let error) = terminalCloseResult { throw error }
      return await snapshot()
    case .closing:
      let result = await withCheckedContinuation {
        (continuation: CheckedContinuation<Result<Void, MetalContractError>, Never>) in
        closeWaiters.append(continuation)
      }
      try result.get()
      return await snapshot()
    case .open:
      state = .closing
    }
    _ = await executionGate.close()
    target.setActive(false)
    if target.maximumInFlightPresentations == 2 {
      await presentationAuthority.invalidatePresentationPipeline()
    }
    if inFlightOperationCount > 0 { await waitForDrain() }
    do {
      await executor.drainPresentationObservations(for: sessionIdentity)
      target.invalidate()
      currentResidentVolume = nil
      try await history.release(ledger: ledger)
      try await blockRanges.release(ledger: ledger)
      context.unregister(sessionIdentity)
      if closesContext, context.isOpen { _ = try await context.closeAndDrain() }
      terminalCloseResult = .success(())
      state = .closed
      finishClose(with: .success(()))
      return await snapshot()
    } catch let error as MetalContractError {
      terminalCloseResult = .failure(error)
      state = .closed
      finishClose(with: .failure(error))
      throw error
    } catch {
      let refusal = MetalContractError.residentVolumeAccountingMismatch
      terminalCloseResult = .failure(refusal)
      state = .closed
      finishClose(with: .failure(refusal))
      throw refusal
    }
  }

  public func snapshot() async -> MetalRenderSessionSnapshot {
    async let executionSnapshot = executionGate.snapshot()
    async let presentationSnapshot = presentationAuthority.snapshot()
    async let resourceSnapshot = ledger.snapshot()
    async let residencySnapshot = residency.snapshot()
    async let observers = executor.presentationObservationSnapshot(for: sessionIdentity)
    return await MetalRenderSessionSnapshot(
      sessionIdentity: sessionIdentity,
      state: state,
      target: target.descriptor,
      inFlightOperationCount: inFlightOperationCount,
      submittedFrameTotal: submittedFrameTotal,
      presentedFrameTotal: presentedFrameTotal,
      suppressedFrameTotal: suppressedFrameTotal,
      failedSubmittedFrameTotal: failedSubmittedFrameTotal,
      retainedTimingObservations: timingObservations,
      pacingEstimator: pacingEstimator,
      policy: policy.snapshot(),
      execution: executionSnapshot,
      presentation: presentationSnapshot,
      resources: resourceSnapshot,
      presentationObservers: observers,
      residency: residencySnapshot
    )
  }

  private func requireOpen() throws {
    try context.requireOpen()
    guard state == .open else {
      throw MetalContractError.residentVolumeSessionClosed
    }
  }

  private func beginOperation() throws {
    try requireOpen()
    let (next, overflow) = inFlightOperationCount.addingReportingOverflow(1)
    guard !overflow else { throw MetalContractError.resourceSizeOverflow }
    inFlightOperationCount = next
  }

  private func finishOperation() {
    guard inFlightOperationCount > 0 else { return }
    inFlightOperationCount -= 1
    if inFlightOperationCount == 0 {
      let waiters = drainWaiters
      drainWaiters = []
      for waiter in waiters { waiter.resume() }
    }
  }

  private func waitForDrain() async {
    guard inFlightOperationCount > 0 else { return }
    await withCheckedContinuation { continuation in
      drainWaiters.append(continuation)
    }
  }

  private func finishClose(with result: Result<Void, MetalContractError>) {
    let waiters = closeWaiters
    closeWaiters = []
    for waiter in waiters { waiter.resume(returning: result) }
  }

  private func totalDuration(
    _ observation: MetalResidentDirectPresentationObservation
  ) throws -> RenderPolicyDuration {
    let (render, firstOverflow) = observation.cpuEncodingDuration.nanoseconds
      .addingReportingOverflow(observation.gpuRenderDuration.nanoseconds)
    let (total, secondOverflow) = render.addingReportingOverflow(
      observation.gpuPresentationDuration.nanoseconds
    )
    guard !firstOverflow, !secondOverflow else {
      throw MetalContractError.resourceSizeOverflow
    }
    return try RenderPolicyDuration(nanoseconds: total)
  }

  private func frameReservationIdentity(
    ticket: ExecutionTicket,
    requestIdentity: VoxeliaDigest
  ) throws -> ResourceReservationIdentity {
    var payload = sessionIdentity.digest.bytes
    payload.append(contentsOf: ticket.contentIdentity.bytes)
    payload.append(contentsOf: requestIdentity.bytes)
    return try ResourceReservationIdentity(
      opaqueIdentity: VoxeliaOpaqueIdentity(
        domain: try VoxeliaDigestDomain("voxelia.metal.render-session-frame.v1"),
        canonicalPayload: payload
      )
    )
  }

  private func increment(_ value: inout UInt64) {
    if value < UInt64.max { value += 1 }
  }
}
