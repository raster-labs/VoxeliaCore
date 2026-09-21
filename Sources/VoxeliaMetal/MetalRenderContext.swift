// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage

/// Shared executor/source accounting. Resources describe the entire context,
/// not any single viewport and not total process or compositor memory.
public struct MetalRenderContextSnapshot: Sendable {
  public let state: MetalRenderSessionState
  public let registeredSessionCount: Int
  public let inFlightSourceOperationCount: Int
  public let resources: ResourceLedgerSnapshot
  public let residency: MetalVolumeResidencySnapshot
  public let presentationObservers: MetalPresentationObserverSnapshot
}

/// One device/queue, ledger and source-residency owner for related views.
/// Source handles borrow this owner's lifetime; closing a viewport releases
/// only its frame/history/range/observer resources. Explicit context close is
/// the boundary that drains all views and releases every retained source.
@MainActor
public final class MetalRenderContext {
  public nonisolated let deviceRegistryID: UInt64
  let executor: MetalVolumeExecutor
  let ledger: BoundedResourceLedger
  let residency: MetalVolumeResidency
  private let maximumSessionCount: Int
  private var state: MetalRenderSessionState = .open
  private var entries: [ExecutionSessionIdentity: ViewResources] = [:]
  private var sourceOperations = 0
  private var sourceWaiters: [CheckedContinuation<Void, Never>] = []
  private var closeWaiters: [CheckedContinuation<Result<Void, MetalContractError>, Never>] = []
  private var terminalCloseResult: Result<Void, MetalContractError>?

  /// Resources remain registered if a facade is dropped without close. The
  /// context can still release them; the facade retains the context, which
  /// holds only a weak reference back, so there is no ownership cycle.
  @MainActor
  private final class ViewResources {
    weak var session: MetalRenderSession?
    let target: MetalLayerPresentationTarget
    let history: MetalPresentationHistory
    let ranges: MetalResidentBlockRanges
    init(_ session: MetalRenderSession, target: MetalLayerPresentationTarget) {
      self.session = session
      self.target = target
      history = session.presentationHistory
      ranges = session.residentBlockRanges
    }
  }

  public init(
    residencyIdentity: MetalVolumeResidencyIdentity,
    ledgerIdentity: ResourceLedgerIdentity,
    resourceBudget: ResourceBudget,
    maximumSessionCount: Int = 64
  ) async throws {
    guard maximumSessionCount > 0 else { throw MetalContractError.resourceSizeOverflow }
    executor = try MetalVolumeExecutor()
    deviceRegistryID = executor.deviceRegistryID
    ledger = BoundedResourceLedger(ledgerIdentity: ledgerIdentity, budget: resourceBudget)
    residency = await executor.makeVolumeResidency(identity: residencyIdentity, ledger: ledger)
    self.maximumSessionCount = maximumSessionCount
  }

  public func makeSession(
    target: MetalLayerPresentationTarget,
    sessionIdentity: ExecutionSessionIdentity,
    presentationAuthorityIdentity: RenderPresentationAuthorityIdentity,
    policyConfiguration: RenderPolicyConfiguration,
    observationCapacity: Int = 64
  ) throws -> MetalRenderSession {
    try MetalRenderSession(context: self, closesContext: false, target: target,
      sessionIdentity: sessionIdentity, presentationAuthorityIdentity: presentationAuthorityIdentity,
      policyConfiguration: policyConfiguration, observationCapacity: observationCapacity)
  }

  func register(_ session: MetalRenderSession, target: MetalLayerPresentationTarget) throws {
    try requireOpen()
    guard entries[session.sessionIdentity] == nil,
      !entries.values.contains(where: { $0.target.descriptor.surfaceIdentity == target.descriptor.surfaceIdentity })
    else { throw MetalContractError.renderContextDuplicateSession }
    guard entries.count < maximumSessionCount else { throw MetalContractError.renderContextSessionLimit }
    entries[session.sessionIdentity] = ViewResources(session, target: target)
  }

  func unregister(_ identity: ExecutionSessionIdentity) { entries.removeValue(forKey: identity) }

  func requireOpen() throws {
    guard state == .open else { throw MetalContractError.residentVolumeSessionClosed }
  }

  var isOpen: Bool { state == .open }

  /// Non-reserving admission for a new representation; publication remains
  /// authoritative if another operation changes the budget before it executes.
  public func preflightResidentVolume(
    _ volume: NativeScalarVolume, gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> ResourceFootprint {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    guard let footprint = try await residency.preflight(volume, gradientFieldFilter: gradientFieldFilter).first
    else { throw MetalContractError.residentVolumeAccountingMismatch }
    try requireOpen()
    return footprint
  }

  public func preflightMaskData(_ data: RenderVolumeMaskData) async throws -> ResourceFootprint {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let footprint = try await residency.preflightMaskData(data)
    try requireOpen()
    return footprint
  }

  public func publishMaskData(_ data: RenderVolumeMaskData) async throws -> MetalResidentMaskDataHandle {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let handle = try await residency.publishMaskData(data)
    try requireOpen()
    return handle
  }

  public func preflightScalarOverlayData(_ overlays: RenderScalarPlaneOverlays,
    maximumByteCount: Int) async throws -> ResourceFootprint {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let footprint = try await residency.preflightScalarOverlayData(overlays, maximumByteCount: maximumByteCount)
    try requireOpen()
    return footprint
  }

  public func publishScalarOverlayData(_ overlays: RenderScalarPlaneOverlays,
    maximumByteCount: Int) async throws -> MetalResidentScalarOverlayDataHandle {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let handle = try await residency.publishScalarOverlayData(overlays, maximumByteCount: maximumByteCount)
    try requireOpen()
    return handle
  }

  public func clear(_ handle: MetalResidentScalarOverlayDataHandle) async throws -> MetalVolumeEvictionObservation {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    return try await residency.clear(handle)
  }

  public func clear(_ handle: MetalResidentMaskDataHandle) async throws -> MetalVolumeEvictionObservation {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    return try await residency.clear(handle)
  }

  public func preflightScalarFieldFloat32(
    _ field: ScalarImageField, component: Int = 0, values: ScalarSamplingValues
  ) async throws -> ResourceFootprint {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let footprint = try await residency.preflightScalarFieldFloat32(field, component: component, values: values)
    try requireOpen()
    return footprint
  }

  public func publish(
    _ volume: NativeScalarVolume,
    replacementPolicy: MetalResidentVolumeReplacementPolicy = .refuseExisting,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> MetalResidentVolumeHandle {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let handle = try await residency.publish(volume, replacementPolicy: replacementPolicy,
      gradientFieldFilter: gradientFieldFilter)
    try requireOpen()
    return handle
  }

  public func publishScalarFieldFloat32(
    _ field: ScalarImageField, component: Int = 0, values: ScalarSamplingValues
  ) async throws -> MetalResidentScalarFieldHandle {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let handle = try await residency.publishScalarFieldFloat32(field, component: component, values: values)
    try requireOpen()
    return handle
  }

  /// Explicit offscreen execution using this context's source, executor and
  /// ledger. This does not acquire a drawable or establish presentation evidence.
  /// The executor bounds transient allocations and releases them before return;
  /// returned readback storage belongs to the caller, not to the context ledger.
  /// Closing the context joins this operation before releasing resident sources.
  public func executeScalarPlaneFloat32(request: ScalarPlaneRenderRequest,
    residentField: MetalResidentScalarFieldHandle, maximumSampleCount: UInt64,
    reservationIdentity: ResourceReservationIdentity, residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneExecutionObservation {
    try await executeScalarRasterFloat32(request: request.rasterRequest, residentField: residentField,
      maximumSampleCount: maximumSampleCount, reservationIdentity: reservationIdentity, residentMaskData: residentMaskData,
      residentScalarOverlayData: residentScalarOverlayData)
  }

  public func executeScalarRasterFloat32(
    request: ScalarRasterRenderRequest,
    residentField: MetalResidentScalarFieldHandle,
    maximumSampleCount: UInt64,
    reservationIdentity: ResourceReservationIdentity, residentMaskData: MetalResidentMaskDataHandle? = nil,
    residentScalarOverlayData: MetalResidentScalarOverlayDataHandle? = nil
  ) async throws -> MetalScalarPlaneExecutionObservation {
    try Task.checkCancellation()
    try beginSourceOperation()
    defer { finishSourceOperation() }
    let result = try await executor.executeScalarRasterFloat32(
      request: request, residentField: residentField, residency: residency,
      maximumSampleCount: maximumSampleCount, ledger: ledger,
      reservationIdentity: reservationIdentity, residentMaskData: residentMaskData, residentScalarOverlayData: residentScalarOverlayData)
    try Task.checkCancellation()
    try requireOpen()
    return result
  }

  /// Eviction is an explicit source-owner operation; views with old handles
  /// subsequently refuse rather than rebinding themselves to another source.
  public func clear(_ handle: MetalResidentVolumeHandle) async throws -> MetalVolumeEvictionObservation {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    return try await residency.clear(handle)
  }

  public func clear(_ handle: MetalResidentScalarFieldHandle) async throws -> MetalVolumeEvictionObservation {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    return try await residency.clear(handle)
  }

  public func handleMemoryPressure() async throws -> [MetalVolumeEvictionObservation] {
    try beginSourceOperation()
    defer { finishSourceOperation() }
    return try await residency.evictAllForMemoryPressure()
  }

  private func beginSourceOperation() throws {
    try requireOpen()
    guard sourceOperations < Int.max else { throw MetalContractError.resourceSizeOverflow }
    sourceOperations += 1
  }

  private func finishSourceOperation() {
    sourceOperations -= 1
    if sourceOperations == 0 {
      let waiters = sourceWaiters
      sourceWaiters = []
      for waiter in waiters { waiter.resume() }
    }
  }

  @discardableResult
  public func closeAndDrain() async throws -> MetalRenderContextSnapshot {
    switch state {
    case .closed:
      try terminalCloseResult?.get()
      return await snapshot()
    case .closing:
      let result = await withCheckedContinuation {
        (continuation: CheckedContinuation<Result<Void, MetalContractError>, Never>) in
        closeWaiters.append(continuation)
      }
      try result.get()
      return await snapshot()
    case .open: state = .closing
    }
    var failure: MetalContractError?
    // Snapshot registration before suspension. Other closes may unregister;
    // each captured resource bundle still has one idempotent release boundary.
    let views = entries
    for (_, resources) in views {
      if let session = resources.session {
        do { _ = try await session.closeAndDrain() }
        catch { failure = failure ?? (error as? MetalContractError ?? .residentVolumeAccountingMismatch) }
      }
      resources.target.setActive(false)
    }
    if sourceOperations > 0 {
      await withCheckedContinuation { sourceWaiters.append($0) }
    }
    await executor.drainPresentationObservations()
    for (_, resources) in views {
      resources.target.invalidate()
      do { try await resources.history.release(ledger: ledger) }
      catch { failure = failure ?? .residentVolumeAccountingMismatch }
      do { try await resources.ranges.release(ledger: ledger) }
      catch { failure = failure ?? .residentVolumeAccountingMismatch }
    }
    do { _ = try await residency.close() }
    catch { failure = failure ?? (error as? MetalContractError ?? .residentVolumeAccountingMismatch) }
    entries = [:]
    let resources = await ledger.snapshot()
    if resources.activeReservationCount != 0 || resources.residentBytes != 0
      || resources.cumulativeReservedBytes != resources.cumulativeReleasedBytes {
      failure = failure ?? .residentVolumeAccountingMismatch
    }
    let result: Result<Void, MetalContractError> = failure.map { .failure($0) } ?? .success(())
    terminalCloseResult = result
    state = .closed
    let waiters = closeWaiters
    closeWaiters = []
    for waiter in waiters { waiter.resume(returning: result) }
    try result.get()
    return await snapshot()
  }

  public func snapshot() async -> MetalRenderContextSnapshot {
    async let resources = ledger.snapshot()
    async let source = residency.snapshot()
    async let observers = executor.presentationObservationSnapshot()
    return await .init(state: state, registeredSessionCount: entries.count,
      inFlightSourceOperationCount: sourceOperations, resources: resources,
      residency: source, presentationObservers: observers)
  }
}
