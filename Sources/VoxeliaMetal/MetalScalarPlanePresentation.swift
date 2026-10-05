// SPDX-License-Identifier: MIT

import VoxeliaExecution
import VoxeliaRendering
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public struct MetalScalarPlaneDirectPresentationObservation: Sendable {
  public let residentField: MetalResidentScalarFieldHandle
  public let residentMaskData: MetalResidentMaskDataHandle?
  public let residentScalarOverlayData: MetalResidentScalarOverlayDataHandle?
  public let result: ScalarPlaneExecutionResult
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
  public let shaderManifest: MetalShaderArtifactManifest
}

public enum MetalScalarPlaneDirectPresentationDecision: Sendable {
  case presented(MetalScalarPlaneDirectPresentationObservation)
  case executionSuppressed(ExecutionSuppressionReason)
  case presentationSuppressed(RenderPresentationSuppressionReason)
}

extension MetalVolumeExecutor {
  /// Float32 plane computation followed by the request's explicit sRGB8 integer
  /// rounding and the shared drawable transaction. Source residency is reused;
  /// the CPU reads one GPU status word, never an image for live presentation.
  /// This operation admits only presentationOnly/displayPremultipliedRGBA8.
  /// On-glass evidence is required unless the caller explicitly selects
  /// scheduled evidence; output-depth and source-cohort qualification are
  /// separate from this backend operation's numeric profile.
  public func executeResidentScalarRasterPresentationFloat32(
    scheduled: ScheduledScalarRasterRequest,
    residentField: MetalResidentScalarFieldHandle,
    residency: MetalVolumeResidency,
    maximumSampleCount: UInt64,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil, residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneDirectPresentationDecision {
    if presentationAuthority.maximumInFlightPresentations == 1 {
      return try await executeRetainedScalarRasterPresentationFloat32(
        scheduled: scheduled, residentField: residentField, residency: residency,
        maximumSampleCount: maximumSampleCount, executionGate: executionGate,
        presentationAuthority: presentationAuthority, target: target, ledger: ledger,
        reservationIdentity: reservationIdentity, evidence: evidence, onGlass: onGlass,
        residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)
    }
    try await presentationAuthority.beginPresentationOperation(scheduled.ticket)
    let decision: MetalScalarPlaneDirectPresentationDecision
    do {
      decision = try await executeRetainedScalarRasterPresentationFloat32(
        scheduled: scheduled, residentField: residentField, residency: residency,
        maximumSampleCount: maximumSampleCount, executionGate: executionGate,
        presentationAuthority: presentationAuthority, target: target, ledger: ledger,
        reservationIdentity: reservationIdentity, evidence: evidence, onGlass: onGlass,
        residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)
    } catch {
      await presentationAuthority.finishPresentationOperation(scheduled.ticket)
      throw error
    }
    await presentationAuthority.finishPresentationOperation(scheduled.ticket)
    return decision
  }

  private func executeRetainedScalarRasterPresentationFloat32(
    scheduled: ScheduledScalarRasterRequest,
    residentField: MetalResidentScalarFieldHandle,
    residency: MetalVolumeResidency,
    maximumSampleCount: UInt64,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil, residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneDirectPresentationDecision {
    try Task.checkCancellation()
    let request = scheduled.request
    guard request.outputIntent == .presentationOnly else {
      throw MetalContractError.unsupportedOutputIntent
    }
    guard request.outputProfile == .displayPremultipliedRGBA8 else {
      throw MetalContractError.unsupportedOutputProfile
    }
    switch try await executionGate.admissionDecision(for: scheduled.ticket) {
    case .suppressed(let reason): return .executionSuppressed(reason)
    case .admitted: break
    }
    let plan = try MetalScalarPlanePlan(request: request, maximumSampleCount: maximumSampleCount)
    let targetDescriptor = await target.descriptor
    let use = try await residency.acquire(
      residentField, expectedSourceIdentity: plan.source.identity,
      expectedDeviceRegistryID: deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    var ownsUse = true
    var maskUse: MetalResidentMaskDataUseToken?
    var overlayUse: MetalResidentScalarOverlayDataUseToken?
    var resourcePermit: ResourceReservationPermit?
    let lifetime = MetalPhysicalAllocationLifetimeProbe()
    do {
      maskUse = try await acquirePlaneMaskUse(request.masking, handle: residentMaskData, residency: residency, ledger: ledger)
      overlayUse = try await acquirePlaneOverlayUse(plan.scalarOverlays, handle: residentScalarOverlayData, residency: residency, ledger: ledger)
      try Task.checkCancellation()
      let bytes = try modeledScalarPlaneBytes(plan, includingSource: false, includingMasks: false, includingOverlays: false, ledger: ledger)
      let permit = try await ledger.reserve(reservationIdentity, requestedBytes: bytes)
      resourcePermit = permit
      let decision = try await performBorrowedScalarPlanePresentation(
        scheduled: scheduled, plan: plan, use: use, maskUse: maskUse, overlayUse: overlayUse, residency: residency, permit: permit,
        physicalLifetime: lifetime, executionGate: executionGate,
        presentationAuthority: presentationAuthority, target: target,
        targetDescriptor: targetDescriptor, evidence: evidence, onGlass: onGlass)
      let physical = lifetime.snapshot()
      guard physical.liveAllocationCount == 0, !physical.hasAccountingViolation else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      try await ledger.release(permit)
      resourcePermit = nil
      if let token = overlayUse { try await residency.release(token); overlayUse = nil }
      if let token = maskUse { try await residency.release(token); maskUse = nil }
      ownsUse = false
      try await residency.release(use)
      switch decision {
      case .executionSuppressed(let reason): return .executionSuppressed(reason)
      case .presentationSuppressed(let reason): return .presentationSuppressed(reason)
      case .presented(let facts):
        return .presented(.init(
          residentField: residentField, residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData, result: facts.result,
          presented: facts.presentation.presented,
          cpuEncodingDuration: facts.cpuEncodingDuration,
          gpuRenderDuration: facts.gpuRenderDuration,
          gpuPresentationDuration: facts.presentation.gpuDuration,
          transientRequestedResourceBytes: permit.footprint.requestedBytes,
          transientAccountedResourceBytes: permit.footprint.accountedBytes,
          transientActualAllocatedBytes: facts.transientActualAllocatedBytes,
          residentActualAllocatedBytes: facts.residentActualAllocatedBytes,
          transientPhysicalAllocationCount: physical.lifetimeAllocationCount,
          transientPhysicalReleaseCount: physical.lifetimeReleaseCount,
          shaderManifest: shaderManifest))
      }
    } catch {
      let physical = lifetime.snapshot()
      let ended = physical.liveAllocationCount == 0 && !physical.hasAccountingViolation
      if ended, let resourcePermit { try? await ledger.release(resourcePermit) }
      if let overlayUse { try? await residency.release(overlayUse) }
      if let maskUse { try? await residency.release(maskUse) }
      if ownsUse { try? await residency.release(use) }
      guard ended else { throw MetalContractError.residentVolumeAccountingMismatch }
      throw error
    }
  }

  private struct ScalarPlanePresentationFacts: Sendable {
    let result: ScalarPlaneExecutionResult
    let presentation: MetalFramePresentationObservation
    let cpuEncodingDuration: RenderPolicyDuration
    let gpuRenderDuration: RenderPolicyDuration
    let transientActualAllocatedBytes: UInt64
    let residentActualAllocatedBytes: UInt64
  }

  private enum ScalarPlanePresentationWorkDecision: Sendable {
    case presented(ScalarPlanePresentationFacts)
    case executionSuppressed(ExecutionSuppressionReason)
    case presentationSuppressed(RenderPresentationSuppressionReason)
  }

  /// No frame or borrowed source escapes this scope. The outer owner checks
  /// physical release before returning transient capacity and the source use.
  private func performBorrowedScalarPlanePresentation(
    scheduled: ScheduledScalarRasterRequest, plan: MetalScalarPlanePlan,
    use: MetalResidentScalarFieldUseToken, maskUse: MetalResidentMaskDataUseToken?,
    overlayUse: MetalResidentScalarOverlayDataUseToken?, residency: MetalVolumeResidency,
    permit: ResourceReservationPermit, physicalLifetime: MetalPhysicalAllocationLifetimeProbe,
    executionGate: LatestWinsExecutionGate, presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget, targetDescriptor: RenderPresentationTargetDescriptor,
    evidence: RenderPresentationEvidence, onGlass: OnGlassSink?
  ) async throws -> ScalarPlanePresentationWorkDecision {
    let lease = try await residency.borrow(use)
    let maskLease: MetalResidentMaskDataLease?
    if let maskUse { maskLease = try await residency.borrow(maskUse) } else { maskLease = nil }
    let overlayLease: MetalResidentScalarOverlayDataLease?
    if let overlayUse { overlayLease = try await residency.borrow(overlayUse) } else { overlayLease = nil }
    let frame = try unsafe renderScalarPlaneFloat32(
      request: scheduled.request, plan: plan, permit: permit, resident: lease,
      physicalLifetime: physicalLifetime, residentMask: maskLease, residentOverlay: overlayLease)
    let result = try ScalarPlaneExecutionResult(
      request: scheduled.request, output: .presentationCompleted, accountedSamples: plan.samples)
    let decision = try await unsafe presentCompletedFrame(
      ticket: scheduled.ticket, result: .scalarPlane(result), frame: frame,
      executionGate: executionGate, presentationAuthority: presentationAuthority,
      target: target, targetDescriptor: targetDescriptor, evidence: evidence, onGlass: onGlass)
    switch decision {
    case .executionSuppressed(let reason): return .executionSuppressed(reason)
    case .presentationSuppressed(let reason): return .presentationSuppressed(reason)
    case .presented(let presentation):
      return .presented(.init(
        result: result, presentation: presentation,
        cpuEncodingDuration: frame.cpuEncodingDuration,
        gpuRenderDuration: frame.gpuRenderDuration,
        transientActualAllocatedBytes: frame.actualAllocatedBytes,
        residentActualAllocatedBytes: lease.actualAllocatedBytes + (maskLease?.actualAllocatedBytes ?? 0) + (overlayLease?.actualAllocatedBytes ?? 0)))
    }
  }
}

extension MetalVolumeExecutor {
  public func executeResidentScalarPlanePresentationFloat32(
    scheduled: ScheduledScalarPlaneRequest, residentField: MetalResidentScalarFieldHandle,
    residency: MetalVolumeResidency, maximumSampleCount: UInt64,
    executionGate: LatestWinsExecutionGate, presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget, ledger: BoundedResourceLedger,
    reservationIdentity: ResourceReservationIdentity,
    evidence: RenderPresentationEvidence = .onGlass, onGlass: OnGlassSink? = nil,
    residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneDirectPresentationDecision {
    try await executeResidentScalarRasterPresentationFloat32(
      scheduled: .init(ticket: scheduled.ticket, request: scheduled.request.rasterRequest),
      residentField: residentField, residency: residency, maximumSampleCount: maximumSampleCount,
      executionGate: executionGate, presentationAuthority: presentationAuthority, target: target,
      ledger: ledger, reservationIdentity: reservationIdentity, evidence: evidence, onGlass: onGlass,
      residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)
  }
}
