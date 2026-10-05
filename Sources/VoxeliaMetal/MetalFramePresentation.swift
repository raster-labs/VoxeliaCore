// SPDX-License-Identifier: MIT

import VoxeliaExecution
import VoxeliaRendering
@unsafe @preconcurrency import Metal

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Encoding of the prepared pixel buffer, distinct from the target attachment.
enum MetalFrameDisplayEncoding: Sendable {
  case linearWithSpatialDither
  case quantizedSRGB8
}

/// Payload-free completion of the common drawable transaction. The enclosing
/// frame scope must finish before its resource owner releases the allocation.
struct MetalFramePresentationObservation: Sendable {
  let presented: RenderPresentedObservation
  let gpuDuration: RenderPolicyDuration
}

enum MetalFramePresentationDecision: Sendable {
  case presented(MetalFramePresentationObservation)
  case executionSuppressed(ExecutionSuppressionReason)
  case presentationSuppressed(RenderPresentationSuppressionReason)
}

extension MetalVolumeExecutor {
  /// One completion, publication and drawable lifecycle for every prepared
  /// workload. Preparation supplies presentation-compatible parameter buffers;
  /// compute uniforms are never interpreted here. This scope owns neither
  /// source residency nor the transient frame's ledger reservation.
  @unsafe
  func presentCompletedFrame(
    ticket: ExecutionTicket,
    result: RenderExecutionResult,
    frame: PreparedPresentationFrame,
    executionGate: LatestWinsExecutionGate,
    presentationAuthority: RenderPresentationAuthority,
    target: MetalLayerPresentationTarget,
    targetDescriptor: RenderPresentationTargetDescriptor,
    history: (any MTLBuffer)? = nil,
    evidence: RenderPresentationEvidence = .onGlass,
    onGlass: OnGlassSink? = nil
  ) async throws -> MetalFramePresentationDecision {
    #if targetEnvironment(simulator)
      // Simulator SDKs expose no drawable presentation timestamps. A caller
      // must explicitly request scheduled evidence on that development surface.
      guard evidence == .scheduled else { throw MetalContractError.presentedTimeUnavailable }
    #endif
    guard target.maximumInFlightPresentations == presentationAuthority.maximumInFlightPresentations else {
      throw RenderingContractError.invalidPresentationCapacity
    }
    var drawableLease: MetalPresentationDrawableLease?
    var committedPermit: RenderPresentationPermit?
    do {
      let completionPermit: ExecutionCompletionPermit
      switch try await executionGate.completionDecision(for: ticket) {
      case .suppressed(let reason): return .executionSuppressed(reason)
      case .completed(let value): completionPermit = value
      }
      let completion = try CompletedRenderExecution(permit: completionPermit, result: result)
      switch try await executionGate.outputDecision(for: completionPermit) {
      case .suppressed(let reason): return .executionSuppressed(reason)
      case .authorized: break
      }
      let presentationPermit: RenderPresentationPermit
      switch try await presentationAuthority.admit(
        completion, on: targetDescriptor.surfaceIdentity
      ) {
      case .suppressed(let reason): return .presentationSuppressed(reason)
      case .admitted(let value): presentationPermit = value
      }
      let semanticLease = try RenderPresentationTargetLeaseDescriptor(
        target: targetDescriptor, permit: presentationPermit)
      var acquired = try await target.acquire(
        semantic: semanticLease, expectedDeviceRegistryID: deviceRegistryID)
      drawableLease = acquired
      switch try await presentationAuthority.commitForPresentation(presentationPermit) {
      case .suppressed(let reason):
        try await target.finish(drawableID: acquired.drawableID)
        drawableLease = nil
        return .presentationSuppressed(reason)
      case .committed(let value): committedPermit = value
      }
      try Task.checkCancellation()
      // Keep each committed semantic frame through its actual observation. If the compositor drops the first
      // drawable, retry it once using the same GPU buffers and a fresh drawable.
      // Neither scheduling nor the elapsed wait upgrades presentation evidence.
      let scheduled: (@Sendable () async -> Void)?
      if presentationAuthority.maximumInFlightPresentations == 2 {
        scheduled = { await presentationAuthority.presentationWasScheduled(presentationPermit) }
      } else { scheduled = nil }
      let presentation: PresentedFrame
      do {
        presentation = try await unsafe present(
          frame: frame, lease: acquired, observationOwner: ticket.sessionIdentity, history: history,
          evidence: evidence, onGlass: onGlass, observationAttempt: .initial,
          scheduled: scheduled)
      } catch let attempt as UnobservedPresentationAttempt {
        // A newer physical commit must never be followed by stale retry pixels.
        // Capacity two reserves an atomic authority fence through retry completion.
        try await presentationAuthority.beginPresentationRetry(presentationPermit)
        try await target.finish(drawableID: acquired.drawableID)
        drawableLease = nil
        try Task.checkCancellation()
        acquired = try await target.acquire(
          semantic: semanticLease, expectedDeviceRegistryID: deviceRegistryID)
        drawableLease = acquired
        let retry = try await unsafe present(
          frame: frame, lease: acquired, observationOwner: ticket.sessionIdentity, history: history,
          evidence: evidence, onGlass: onGlass)
        let (totalGPU, overflow) = retry.gpuDuration.nanoseconds.addingReportingOverflow(
          attempt.gpuDuration.nanoseconds)
        guard !overflow else { throw MetalContractError.gpuTimingUnavailable }
        presentation = try .init(instant: retry.instant, evidence: retry.evidence,
          gpuDuration: .init(nanoseconds: totalGPU))
      }
      let presented: RenderPresentedObservation
      switch try await presentationAuthority.recordPresented(
        presentationPermit, at: presentation.instant, evidence: presentation.evidence
      ) {
      case .suppressed: throw MetalContractError.drawableLeaseMismatch
      case .recorded(let value): presented = value
      }
      committedPermit = nil
      try await target.finish(drawableID: acquired.drawableID)
      drawableLease = nil
      return .presented(.init(presented: presented, gpuDuration: presentation.gpuDuration))
    } catch {
      if let committedPermit {
        try? await presentationAuthority.abandonPresentationCommit(committedPermit)
        await target.invalidate()
      }
      if let drawableLease {
        try? await target.finish(drawableID: drawableLease.drawableID)
      }
      throw error
    }
  }
}
