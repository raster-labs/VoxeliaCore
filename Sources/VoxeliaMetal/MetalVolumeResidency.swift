// SPDX-License-Identifier: MIT

import Foundation
@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public struct MetalVolumeResidencyIdentity: Hashable, Sendable {
  public let digest: VoxeliaDigest

  public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.metal.volume-residency.v1")
    )
    encoder.append(opaqueIdentity.domain.rawValue)
    encoder.append(opaqueIdentity.digest)
    digest = encoder.finalize()
  }
}

/// An immutable, Sendable identity for one published volume. The handle does
/// not expose a Metal resource, address, source payload, or device object.
public struct MetalResidentVolumeHandle: Hashable, Sendable {
  public let contentIdentity: VoxeliaDigest
  /// Admitted auxiliary field; the original samples remain first and unchanged.
  public let gradientFieldFilter: RenderGradientFieldFilter

  let residencyIdentity: MetalVolumeResidencyIdentity
  let volumeIdentity: VoxeliaDigest
  let generation: UInt64
  let deviceRegistryID: UInt64

  init(
    residencyIdentity: MetalVolumeResidencyIdentity,
    volumeIdentity: VoxeliaDigest,
    generation: UInt64,
    deviceRegistryID: UInt64,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) throws {
    self.residencyIdentity = residencyIdentity
    self.volumeIdentity = volumeIdentity
    self.generation = generation
    self.deviceRegistryID = deviceRegistryID
    self.gradientFieldFilter = gradientFieldFilter
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain(
        gradientFieldFilter == .none
          ? "voxelia.metal.resident-volume-handle.v1"
          : "voxelia.metal.resident-volume-handle.v2")
    )
    encoder.append(residencyIdentity.digest)
    encoder.append(volumeIdentity)
    encoder.append(generation)
    encoder.append(deviceRegistryID)
    if gradientFieldFilter != .none { encoder.append(gradientFieldFilter.rawValue) }
    contentIdentity = encoder.finalize()
  }
}

public enum MetalResidentVolumeReplacementPolicy: String, Hashable, Sendable {
  case refuseExisting
  case replaceExisting
}

public enum MetalVolumeEvictionReason: String, Hashable, Sendable {
  case explicitClear
  case memoryPressure
  case replacement
  case sessionClosed
}

public enum MetalVolumeResidencyState: String, Hashable, Sendable {
  case empty
  case publishing
  case resident
  case evicting
  case closed
}

public struct MetalVolumeEvictionObservation: Hashable, Sendable {
  public let reason: MetalVolumeEvictionReason
  public let requestedBytes: UInt64
  public let accountedBytes: UInt64
  public let actualAllocatedBytes: UInt64
}

/// Bounded resource-owner facts for the volume slot and retained scalar fields.
/// No source identity or Metal object is published through this snapshot.
public struct MetalVolumeResidencySnapshot: Hashable, Sendable {
  public let residencyIdentity: MetalVolumeResidencyIdentity
  public let ledgerIdentity: ResourceLedgerIdentity
  public let state: MetalVolumeResidencyState
  public let residentVolumeCount: Int
  public let residentScalarFieldCount: Int
  public let residentMaskDataCount: Int
  public let residentScalarOverlayDataCount: Int
  public let activeUseCount: Int
  public let requestedResidentBytes: UInt64
  public let accountedResidentBytes: UInt64
  public let actualResidentBytes: UInt64
  public let highWaterAccountedBytes: UInt64
  public let highWaterActualBytes: UInt64
  public let livePhysicalAllocationCount: Int
  public let highWaterPhysicalAllocationCount: Int
  public let lifetimePhysicalAllocationCount: UInt64
  public let lifetimePhysicalReleaseCount: UInt64
  public let physicalAllocationAccountingViolation: Bool
  public let lifetimePublicationCount: UInt64
  public let lifetimeEvictionCount: UInt64
  public let lifetimeReuseCount: UInt64
}

struct MetalPhysicalAllocationLifetimeSnapshot: Hashable, Sendable {
  let liveAllocationCount: Int
  let highWaterAllocationCount: Int
  let lifetimeAllocationCount: UInt64
  let lifetimeReleaseCount: UInt64
  let hasAccountingViolation: Bool
}

final class MetalPhysicalAllocationLifetimeProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var liveAllocationCount = 0
  private var highWaterAllocationCount = 0
  private var lifetimeAllocationCount: UInt64 = 0
  private var lifetimeReleaseCount: UInt64 = 0
  private var hasAccountingViolation = false

  func acquire(allocationCount: Int) {
    lock.lock()
    defer { lock.unlock() }
    guard allocationCount > 0,
      liveAllocationCount <= Int.max - allocationCount
    else {
      hasAccountingViolation = true
      return
    }
    liveAllocationCount += allocationCount
    highWaterAllocationCount = max(highWaterAllocationCount, liveAllocationCount)
    lifetimeAllocationCount = Self.saturatingAdd(
      lifetimeAllocationCount,
      UInt64(allocationCount)
    )
  }

  func release(allocationCount: Int) {
    lock.lock()
    defer { lock.unlock() }
    guard allocationCount > 0, liveAllocationCount >= allocationCount else {
      hasAccountingViolation = true
      return
    }
    liveAllocationCount -= allocationCount
    lifetimeReleaseCount = Self.saturatingAdd(
      lifetimeReleaseCount,
      UInt64(allocationCount)
    )
  }

  func snapshot() -> MetalPhysicalAllocationLifetimeSnapshot {
    lock.lock()
    defer { lock.unlock() }
    return MetalPhysicalAllocationLifetimeSnapshot(
      liveAllocationCount: liveAllocationCount,
      highWaterAllocationCount: highWaterAllocationCount,
      lifetimeAllocationCount: lifetimeAllocationCount,
      lifetimeReleaseCount: lifetimeReleaseCount,
      hasAccountingViolation: hasAccountingViolation
    )
  }

  private static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? UInt64.max : sum
  }
}

final class MetalResidentBufferBox: @unchecked Sendable {
  let buffer: any MTLBuffer
  private let lifetimeProbe: MetalPhysicalAllocationLifetimeProbe

  init(
    buffer: any MTLBuffer,
    lifetimeProbe: MetalPhysicalAllocationLifetimeProbe
  ) {
    self.buffer = buffer
    self.lifetimeProbe = lifetimeProbe
    lifetimeProbe.acquire(allocationCount: 1)
  }

  deinit {
    lifetimeProbe.release(allocationCount: 1)
  }
}

struct MetalResidentVolumeUseToken: Hashable, Sendable {
  let residencyIdentity: MetalVolumeResidencyIdentity
  let handle: MetalResidentVolumeHandle
  let useIdentity: UInt64
}

struct MetalResidentVolumeLease: @unchecked Sendable {
  let useToken: MetalResidentVolumeUseToken
  let buffer: MetalResidentBufferBox
  let actualAllocatedBytes: UInt64
}

/// One owner for the volume slot and retained scalar fields on a device and
/// ledger. Every resource uses the same lease, eviction and close machinery.
/// The historical volume API retains its single-volume replacement semantics.
public actor MetalVolumeResidency {
  public nonisolated let residencyIdentity: MetalVolumeResidencyIdentity
  public nonisolated let ledgerIdentity: ResourceLedgerIdentity

  private enum EntryState {
    case resident
    case evicting(MetalVolumeEvictionReason)
  }

  private struct Entry {
    let handle: MetalResidentResourceIdentity
    let gradientFieldFilter: RenderGradientFieldFilter?
    var buffer: MetalResidentBufferBox?
    let permit: ResourceReservationPermit
    let actualAllocatedBytes: UInt64
    var state: EntryState
    var activeUses: Set<UInt64>
    var releaseStarted: Bool
    var releaseWaiters: [CheckedContinuation<Result<Void, MetalContractError>, Never>]
  }

  private let device: any MTLDevice
  private let ledger: BoundedResourceLedger
  #if DEBUG
    private let residentBufferDidAllocate: (@Sendable () -> Void)?
  #endif
  private let physicalAllocationLifetime = MetalPhysicalAllocationLifetimeProbe()
  private var entries: [MetalResidentResourceSlot: Entry] = [:]
  private var entry: Entry? {
    get { entries[.volume] }
    set { entries[.volume] = newValue }
  }
  private var issuedGeneration: UInt64 = 0
  private var useSequence: UInt64 = 0
  private var isClosed = false
  private var isPublishing = false
  private var isEvictingAll = false
  private var publishingWaiters: [CheckedContinuation<Void, Never>] = []
  private var exactlyValidatedVolumeIdentity: VoxeliaDigest?
  private var exactlyValidatedUploadIdentity: VoxeliaDigest?
  private var highWaterAccountedBytes: UInt64 = 0
  private var highWaterActualBytes: UInt64 = 0
  private var lifetimePublicationCount: UInt64 = 0
  private var lifetimeEvictionCount: UInt64 = 0
  private var lifetimeReuseCount: UInt64 = 0

  init(
    residencyIdentity: MetalVolumeResidencyIdentity,
    ledger: BoundedResourceLedger,
    device: any MTLDevice
  ) {
    self.residencyIdentity = residencyIdentity
    ledgerIdentity = ledger.ledgerIdentity
    self.ledger = ledger
    self.device = device
    #if DEBUG
      residentBufferDidAllocate = nil
    #endif
  }

  #if DEBUG
    init(
      residencyIdentity: MetalVolumeResidencyIdentity,
      ledger: BoundedResourceLedger,
      device: any MTLDevice,
      residentBufferDidAllocate: @escaping @Sendable () -> Void
    ) {
      self.residencyIdentity = residencyIdentity
      ledgerIdentity = ledger.ledgerIdentity
      self.ledger = ledger
      self.device = device
      self.residentBufferDidAllocate = residentBufferDidAllocate
    }
  #endif

  public func publish(
    _ volume: NativeScalarVolume,
    replacementPolicy: MetalResidentVolumeReplacementPolicy = .refuseExisting,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> MetalResidentVolumeHandle {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    isPublishing = true
    var unownedPermit: ResourceReservationPermit?
    do {
      if let currentVolumeIdentity = entry?.handle.inputIdentity {
        guard
          currentVolumeIdentity != volume.contentIdentity
            || entry?.gradientFieldFilter != gradientFieldFilter,
          replacementPolicy == .replaceExisting
        else {
          throw MetalContractError.residentVolumeDuplicate
        }
        _ = try await evictCurrent(reason: .replacement, expectedHandle: nil)
      }
      guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
      try validate(volume)
      let sampleCount = try validatedSampleCountForPublication(volume)
      try Task.checkCancellation()
      let storedCount = try MetalGradientField.storedSampleCount(
        sampleCount, filter: gradientFieldFilter)
      let requestedBytes = try modeledResidentRequestedBytes(sampleCount: storedCount)
      let (generation, generationOverflow) = issuedGeneration.addingReportingOverflow(1)
      guard !generationOverflow else { throw MetalContractError.resourceSizeOverflow }
      let reservationIdentity = try makeReservationIdentity(
        volumeIdentity: volume.contentIdentity,
        generation: generation
      )
      do {
        unownedPermit = try await ledger.reserve(
          reservationIdentity,
          requestedBytes: requestedBytes
        )
      } catch StorageContractError.resourceBudgetExceeded {
        throw MetalContractError.residentVolumeBudgetExceeded
      }
      try Task.checkCancellation()
      guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
      guard let permit = unownedPermit else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let handle = try MetalResidentVolumeHandle(
        residencyIdentity: residencyIdentity,
        volumeIdentity: volume.contentIdentity,
        generation: generation,
        deviceRegistryID: device.registryID,
        gradientFieldFilter: gradientFieldFilter
      )
      let created = try unsafe makeResidentBuffer(
        volume,
        sampleCount: sampleCount,
        gradientFieldFilter: gradientFieldFilter,
        maximumAccountedBytes: permit.footprint.accountedBytes
      )
      entry = Entry(
        handle: handle.resourceIdentity,
        gradientFieldFilter: gradientFieldFilter,
        buffer: created.buffer,
        permit: permit,
        actualAllocatedBytes: created.actualAllocatedBytes,
        state: .resident,
        activeUses: [],
        releaseStarted: false,
        releaseWaiters: []
      )
      unownedPermit = nil
      issuedGeneration = generation
      increment(&lifetimePublicationCount)
      highWaterAccountedBytes = max(
        highWaterAccountedBytes,
        totalAccountedBytes
      )
      highWaterActualBytes = max(
        highWaterActualBytes,
        totalActualBytes
      )
      finishPublishing()
      return handle
    } catch {
      if let unownedPermit {
        try? await ledger.release(unownedPermit)
      }
      finishPublishing()
      throw error
    }
  }

  /// Retains a Float32 corner field independently of viewport, depth and display
  /// mapping. Repeated publication of the same included-value source reuses the
  /// handle. The owner, rather than individual views, decides when to clear it.
  public func publishScalarFieldFloat32(
    _ field: ScalarImageField, component: Int = 0, values: ScalarSamplingValues
  ) async throws -> MetalResidentScalarFieldHandle {
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    let source = try MetalScalarFieldSource(field: field, component: component, values: values)
    let resource = try await publishImmutableField(source, slot: .scalarField(source.identity))
    return try MetalResidentScalarFieldHandle(residencyIdentity: residencyIdentity,
      sourceIdentity: source.identity, generation: resource.generation, deviceRegistryID: device.registryID)
  }

  public func publishMaskData(_ data: RenderVolumeMaskData) async throws -> MetalResidentMaskDataHandle {
    let source = MetalVolumeMaskSource(data: data)
    let resource = try await publishImmutableField(source, slot: .maskData(source.identity))
    return try MetalResidentMaskDataHandle(residencyIdentity: residencyIdentity,
      dataIdentity: source.identity, generation: resource.generation, deviceRegistryID: device.registryID)
  }

  public func publishScalarOverlayData(_ overlays: RenderScalarPlaneOverlays,
    maximumByteCount: Int) async throws -> MetalResidentScalarOverlayDataHandle {
    let source = try MetalScalarOverlaySource(overlays, maximumByteCount: maximumByteCount)
    let resource = try await publishImmutableField(source, slot: .scalarOverlayData(source.identity))
    return try MetalResidentScalarOverlayDataHandle(residencyIdentity: residencyIdentity,
      dataIdentity: source.identity, generation: resource.generation, deviceRegistryID: device.registryID)
  }

  private func immutableResourceIdentity(slot: MetalResidentResourceSlot,
    input: VoxeliaDigest, generation: UInt64) throws -> MetalResidentResourceIdentity {
    switch slot {
    case .scalarField:
      return try MetalResidentScalarFieldHandle(residencyIdentity: residencyIdentity,
        sourceIdentity: input, generation: generation, deviceRegistryID: device.registryID).resourceIdentity
    case .maskData:
      return try MetalResidentMaskDataHandle(residencyIdentity: residencyIdentity,
        dataIdentity: input, generation: generation, deviceRegistryID: device.registryID).resourceIdentity
    case .scalarOverlayData:
      return try MetalResidentScalarOverlayDataHandle(residencyIdentity: residencyIdentity,
        dataIdentity: input, generation: generation, deviceRegistryID: device.registryID).resourceIdentity
    case .volume: throw MetalContractError.residentVolumeAccountingMismatch
    }
  }

  private func publishImmutableField(_ source: some MetalResidentUploadSource,
    slot: MetalResidentResourceSlot) async throws -> MetalResidentResourceIdentity {
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isEvictingAll else { throw MetalContractError.residentVolumeEvicted }
    if let existing = entries[slot] {
      guard case .resident = existing.state, existing.buffer != nil else {
        throw MetalContractError.residentVolumeEvicted
      }
      return existing.handle
    }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    isPublishing = true
    var unownedPermit: ResourceReservationPermit?
    do {
      guard source.byteCount <= device.maxBufferLength else {
        throw MetalContractError.resourceSizeOverflow
      }
      if exactlyValidatedUploadIdentity != source.identity {
        try source.validateValues()
        exactlyValidatedUploadIdentity = source.identity
      }
      let requestedBytes = try modeledResidentBytes(
        byteCount: source.byteCount,
        granularity: ledger.budget.allocationGranularityBytes)
      let (generation, overflow) = issuedGeneration.addingReportingOverflow(1)
      guard !overflow else { throw MetalContractError.resourceSizeOverflow }
      let identity = try makeReservationIdentity(
        volumeIdentity: source.identity, generation: generation)
      do {
        unownedPermit = try await ledger.reserve(identity, requestedBytes: requestedBytes)
      } catch StorageContractError.resourceBudgetExceeded {
        throw MetalContractError.residentVolumeBudgetExceeded
      }
      try Task.checkCancellation()
      guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
      guard let permit = unownedPermit else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let handle = try immutableResourceIdentity(slot: slot, input: source.identity, generation: generation)
      let created = try unsafe makeImmutableFieldBuffer(
        source,
        maximumAccountedBytes: permit.footprint.accountedBytes)
      entries[slot] = Entry(
        handle: handle, gradientFieldFilter: nil,
        buffer: created.buffer, permit: permit, actualAllocatedBytes: created.actualAllocatedBytes,
        state: .resident, activeUses: [], releaseStarted: false, releaseWaiters: [])
      unownedPermit = nil
      issuedGeneration = generation
      increment(&lifetimePublicationCount)
      highWaterAccountedBytes = max(highWaterAccountedBytes, totalAccountedBytes)
      highWaterActualBytes = max(highWaterActualBytes, totalActualBytes)
      finishPublishing()
      return handle
    } catch {
      if let unownedPermit { try? await ledger.release(unownedPermit) }
      finishPublishing()
      throw error
    }
  }

  /// Exact prospective source-buffer footprint, without allocation or ledger
  /// reservation. Existing resources remain part of ledger capacity admission.
  public func preflightScalarFieldFloat32(
    _ field: ScalarImageField, component: Int = 0, values: ScalarSamplingValues
  ) async throws -> ResourceFootprint {
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    let source = try MetalScalarFieldSource(field: field, component: component, values: values)
    return try await preflightImmutableField(source, slot: .scalarField(source.identity))
  }

  public func preflightMaskData(_ data: RenderVolumeMaskData) async throws -> ResourceFootprint {
    let source = MetalVolumeMaskSource(data: data)
    return try await preflightImmutableField(source, slot: .maskData(source.identity))
  }

  public func preflightScalarOverlayData(_ overlays: RenderScalarPlaneOverlays,
    maximumByteCount: Int) async throws -> ResourceFootprint {
    let source = try MetalScalarOverlaySource(overlays, maximumByteCount: maximumByteCount)
    return try await preflightImmutableField(source, slot: .scalarOverlayData(source.identity))
  }

  private func preflightImmutableField(_ source: some MetalResidentUploadSource,
    slot: MetalResidentResourceSlot) async throws -> ResourceFootprint {
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll, entries[slot] == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    guard source.byteCount <= device.maxBufferLength else {
      throw MetalContractError.resourceSizeOverflow
    }
    try source.validateValues()
    exactlyValidatedUploadIdentity = source.identity
    let requested = try modeledResidentBytes(
      byteCount: source.byteCount,
      granularity: ledger.budget.allocationGranularityBytes)
    let footprints: [ResourceFootprint]
    do {
      footprints = try await ledger.preflight(requestedBytes: [requested])
    } catch StorageContractError.resourceBudgetExceeded {
      throw MetalContractError.residentVolumeBudgetExceeded
    }
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll, entries[slot] == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    guard let footprint = footprints.first else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    return footprint
  }

  public func clear(_ handle: MetalResidentScalarFieldHandle) async throws
    -> MetalVolumeEvictionObservation
  {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    guard
      let observation = try await evictResource(
        in: handle.resourceIdentity.slot,
        reason: .explicitClear, expectedHandle: handle.resourceIdentity)
    else {
      throw missingOrEvicted(for: handle.resourceIdentity)
    }
    return observation
  }

  public func clear(_ handle: MetalResidentMaskDataHandle) async throws
    -> MetalVolumeEvictionObservation
  {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    guard
      let observation = try await evictResource(
        in: handle.resourceIdentity.slot,
        reason: .explicitClear, expectedHandle: handle.resourceIdentity)
    else {
      throw missingOrEvicted(for: handle.resourceIdentity)
    }
    return observation
  }

  public func clear(_ handle: MetalResidentScalarOverlayDataHandle) async throws
    -> MetalVolumeEvictionObservation {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    guard let observation = try await evictResource(in: handle.resourceIdentity.slot,
      reason: .explicitClear, expectedHandle: handle.resourceIdentity)
    else { throw missingOrEvicted(for: handle.resourceIdentity) }
    return observation
  }

  @unsafe
  private func makeImmutableFieldBuffer(
    _ source: some MetalResidentUploadSource,
    maximumAccountedBytes: UInt64
  ) throws -> CreatedResidentBuffer {
    guard let buffer = device.makeBuffer(length: source.byteCount, options: .storageModeShared)
    else {
      throw MetalContractError.resourceAllocationFailed
    }
    let tracked = MetalResidentBufferBox(buffer: buffer, lifetimeProbe: physicalAllocationLifetime)
    #if DEBUG
      residentBufferDidAllocate?()
    #endif
    guard let bytes = UInt64(exactly: buffer.allocatedSize), bytes <= maximumAccountedBytes else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    try unsafe source.fill(buffer)
    return .init(buffer: tracked, actualAllocatedBytes: bytes)
  }

  /// Returns the exact device-specific footprint for an initial publication
  /// without allocating a Metal resource or creating a ledger reservation.
  func preflight(
    _ volume: NativeScalarVolume,
    additionalRequestedBytes: UInt64? = nil,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> [ResourceFootprint] {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll, entry == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    try validate(volume)
    let sampleCount = try validatedCalibratedSampleCount(volume)
    exactlyValidatedVolumeIdentity = volume.contentIdentity
    let storedCount = try MetalGradientField.storedSampleCount(
      sampleCount, filter: gradientFieldFilter)
    let volumeRequestedBytes = try modeledResidentRequestedBytes(sampleCount: storedCount)
    let requests =
      if let additionalRequestedBytes {
        [volumeRequestedBytes, additionalRequestedBytes]
      } else {
        [volumeRequestedBytes]
      }
    let footprints: [ResourceFootprint]
    do {
      footprints = try await ledger.preflight(requestedBytes: requests)
    } catch StorageContractError.resourceBudgetExceeded {
      throw MetalContractError.residentVolumeBudgetExceeded
    } catch StorageContractError.resourceAccountingOverflow,
      StorageContractError.resourceFootprintOverflow,
      StorageContractError.invalidResourceFootprint
    {
      throw MetalContractError.resourceSizeOverflow
    }
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll, entry == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    return footprints
  }

  public func clear(
    _ handle: MetalResidentVolumeHandle
  ) async throws -> MetalVolumeEvictionObservation {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    guard
      let observation = try await evictCurrent(
        reason: .explicitClear,
        expectedHandle: handle
      )
    else {
      throw missingOrEvicted(for: handle)
    }
    return observation
  }

  public func evictForMemoryPressure() async throws -> MetalVolumeEvictionObservation? {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    return try await evictCurrent(reason: .memoryPressure, expectedHandle: nil)
  }

  /// Closes every retained resource and waits for active uses. The optional
  /// return preserves the historical volume-slot receipt; scalar-field release
  /// is included in the owner snapshot's aggregate accounting.
  @discardableResult
  public func close() async throws -> MetalVolumeEvictionObservation? {
    isClosed = true
    if isPublishing { await waitForPublishing() }
    let observations = try await evictAll(reason: .sessionClosed)
    return observations.first { $0.0 == .volume }?.1
  }

  /// Evicts both the volume slot and scalar fields through their shared leases.
  public func evictAllForMemoryPressure() async throws -> [MetalVolumeEvictionObservation] {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, !isEvictingAll else { throw MetalContractError.residentVolumeDuplicate }
    isEvictingAll = true
    defer { isEvictingAll = false }
    return try await evictAll(reason: .memoryPressure).map(\.1)
  }

  private var totalRequestedBytes: UInt64 {
    entries.values.reduce(0) { $0 + $1.permit.footprint.requestedBytes }
  }
  private var totalAccountedBytes: UInt64 {
    entries.values.reduce(0) { $0 + $1.permit.footprint.accountedBytes }
  }
  private var totalActualBytes: UInt64 {
    entries.values.reduce(0) { $0 + ($1.buffer == nil ? 0 : $1.actualAllocatedBytes) }
  }

  public func snapshot() -> MetalVolumeResidencySnapshot {
    let physicalLifetime = physicalAllocationLifetime.snapshot()
    let state: MetalVolumeResidencyState
    if isClosed {
      state = .closed
    } else if isEvictingAll {
      state = .evicting
    } else if !entries.isEmpty {
      state =
        entries.values.contains { if case .evicting = $0.state { true } else { false } }
        ? .evicting : .resident
    } else if isPublishing {
      state = .publishing
    } else {
      state = .empty
    }
    return MetalVolumeResidencySnapshot(
      residencyIdentity: residencyIdentity,
      ledgerIdentity: ledgerIdentity,
      state: state,
      residentVolumeCount: entry?.buffer == nil ? 0 : 1,
      residentScalarFieldCount: entries.filter {
        if case .scalarField = $0.key { $0.value.buffer != nil } else { false }
      }.count,
      residentMaskDataCount: entries.filter {
        if case .maskData = $0.key { $0.value.buffer != nil } else { false }
      }.count,
      residentScalarOverlayDataCount: entries.filter {
        if case .scalarOverlayData = $0.key { $0.value.buffer != nil } else { false }
      }.count,
      activeUseCount: entries.values.reduce(0) { $0 + $1.activeUses.count },
      requestedResidentBytes: totalRequestedBytes,
      accountedResidentBytes: totalAccountedBytes,
      actualResidentBytes: totalActualBytes,
      highWaterAccountedBytes: highWaterAccountedBytes,
      highWaterActualBytes: highWaterActualBytes,
      livePhysicalAllocationCount: physicalLifetime.liveAllocationCount,
      highWaterPhysicalAllocationCount: physicalLifetime.highWaterAllocationCount,
      lifetimePhysicalAllocationCount: physicalLifetime.lifetimeAllocationCount,
      lifetimePhysicalReleaseCount: physicalLifetime.lifetimeReleaseCount,
      physicalAllocationAccountingViolation: physicalLifetime.hasAccountingViolation,
      lifetimePublicationCount: lifetimePublicationCount,
      lifetimeEvictionCount: lifetimeEvictionCount,
      lifetimeReuseCount: lifetimeReuseCount
    )
  }

  func acquire(
    _ handle: MetalResidentVolumeHandle,
    expectedVolumeIdentity: VoxeliaDigest,
    expectedDeviceRegistryID: UInt64,
    expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws -> MetalResidentVolumeUseToken {
    let use = try acquireResource(
      handle.resourceIdentity, expectedInputIdentity: expectedVolumeIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID,
      expectedLedgerIdentity: expectedLedgerIdentity)
    return .init(residencyIdentity: residencyIdentity, handle: handle, useIdentity: use)
  }

  func acquire(
    _ handle: MetalResidentScalarFieldHandle,
    expectedSourceIdentity: VoxeliaDigest,
    expectedDeviceRegistryID: UInt64,
    expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws -> MetalResidentScalarFieldUseToken {
    let use = try acquireResource(
      handle.resourceIdentity, expectedInputIdentity: expectedSourceIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID,
      expectedLedgerIdentity: expectedLedgerIdentity)
    return .init(residencyIdentity: residencyIdentity, handle: handle, useIdentity: use)
  }

  func acquire(
    _ handle: MetalResidentMaskDataHandle,
    expectedDataIdentity: VoxeliaDigest,
    expectedDeviceRegistryID: UInt64,
    expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws -> MetalResidentMaskDataUseToken {
    let use = try acquireResource(
      handle.resourceIdentity, expectedInputIdentity: expectedDataIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID,
      expectedLedgerIdentity: expectedLedgerIdentity)
    return .init(residencyIdentity: residencyIdentity, handle: handle, useIdentity: use)
  }

  func acquire(_ handle: MetalResidentScalarOverlayDataHandle,
    expectedDataIdentity: VoxeliaDigest, expectedDeviceRegistryID: UInt64,
    expectedLedgerIdentity: ResourceLedgerIdentity) throws -> MetalResidentScalarOverlayDataUseToken {
    let use = try acquireResource(handle.resourceIdentity, expectedInputIdentity: expectedDataIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID, expectedLedgerIdentity: expectedLedgerIdentity)
    return .init(residencyIdentity: residencyIdentity, handle: handle, useIdentity: use)
  }

  private func acquireResource(
    _ handle: MetalResidentResourceIdentity, expectedInputIdentity: VoxeliaDigest,
    expectedDeviceRegistryID: UInt64, expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws -> UInt64 {
    var current = try validatedResource(handle, expectedInputIdentity: expectedInputIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID, expectedLedgerIdentity: expectedLedgerIdentity)
    let (nextUse, overflow) = useSequence.addingReportingOverflow(1)
    guard !overflow else { throw MetalContractError.resourceSizeOverflow }
    useSequence = nextUse
    current.activeUses.insert(nextUse)
    entries[handle.slot] = current
    increment(&lifetimeReuseCount)
    return nextUse
  }

  /// Point-in-time validation only: no use token, reuse count, buffer or reservation.
  func validateResidentPresentationResources(
    volume: MetalResidentVolumeHandle, mask: MetalResidentMaskDataHandle?, request: RenderRequest,
    expectedDeviceRegistryID: UInt64, expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws {
    try Task.checkCancellation()
    let resident = try validatedResource(volume.resourceIdentity,
      expectedInputIdentity: request.scene.volume.contentIdentity,
      expectedDeviceRegistryID: expectedDeviceRegistryID, expectedLedgerIdentity: expectedLedgerIdentity)
    let filter = request.scene.headlightPolicy?.gradientFieldFilter ?? .none
    guard resident.gradientFieldFilter == volume.gradientFieldFilter,
      filter == .none || volume.gradientFieldFilter == filter else {
      throw MetalContractError.residentGradientFieldMismatch
    }
    if let masking = request.scene.masking {
      guard let mask else { throw MetalContractError.residentVolumeMissing }
      _ = try validatedResource(mask.resourceIdentity, expectedInputIdentity: masking.data.contentIdentity,
        expectedDeviceRegistryID: expectedDeviceRegistryID, expectedLedgerIdentity: expectedLedgerIdentity)
    } else if mask != nil {
      throw MetalContractError.residentVolumeContentMismatch
    }
  }

  private func validatedResource(
    _ handle: MetalResidentResourceIdentity, expectedInputIdentity: VoxeliaDigest,
    expectedDeviceRegistryID: UInt64, expectedLedgerIdentity: ResourceLedgerIdentity
  ) throws -> Entry {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard handle.residencyIdentity == residencyIdentity else {
      throw MetalContractError.residentVolumeForeignHandle
    }
    guard handle.deviceRegistryID == device.registryID,
      expectedDeviceRegistryID == device.registryID
    else {
      throw MetalContractError.residentVolumeDeviceMismatch
    }
    guard expectedLedgerIdentity == ledgerIdentity else {
      throw MetalContractError.residentVolumeForeignHandle
    }
    guard let current = entries[handle.slot], current.handle == handle else {
      throw missingOrEvicted(for: handle)
    }
    guard case .resident = current.state else { throw MetalContractError.residentVolumeEvicted }
    guard current.buffer != nil else { throw MetalContractError.residentVolumeAccountingMismatch }
    guard handle.inputIdentity == expectedInputIdentity else {
      throw MetalContractError.residentVolumeContentMismatch
    }
    return current
  }

  func borrow(_ useToken: MetalResidentVolumeUseToken) throws -> MetalResidentVolumeLease {
    let (buffer, bytes) = try borrowResource(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
    return .init(useToken: useToken, buffer: buffer, actualAllocatedBytes: bytes)
  }

  func borrow(_ useToken: MetalResidentScalarFieldUseToken) throws -> MetalResidentScalarFieldLease
  {
    let (buffer, bytes) = try borrowResource(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
    return .init(useToken: useToken, buffer: buffer, actualAllocatedBytes: bytes)
  }

  func borrow(_ useToken: MetalResidentMaskDataUseToken) throws -> MetalResidentMaskDataLease
  {
    let (buffer, bytes) = try borrowResource(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
    return .init(useToken: useToken, buffer: buffer, actualAllocatedBytes: bytes)
  }

  func borrow(_ useToken: MetalResidentScalarOverlayDataUseToken) throws -> MetalResidentScalarOverlayDataLease {
    let (buffer, bytes) = try borrowResource(useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
    return .init(useToken: useToken, buffer: buffer, actualAllocatedBytes: bytes)
  }

  private func borrowResource(
    _ handle: MetalResidentResourceIdentity,
    owner: MetalVolumeResidencyIdentity, useIdentity: UInt64
  ) throws -> (MetalResidentBufferBox, UInt64) {
    guard owner == residencyIdentity, let current = entries[handle.slot],
      current.handle == handle, current.activeUses.contains(useIdentity),
      let buffer = current.buffer
    else { throw MetalContractError.residentVolumeAccountingMismatch }
    return (buffer, current.actualAllocatedBytes)
  }

  func release(_ useToken: MetalResidentVolumeUseToken) async throws {
    try await releaseResourceUse(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
  }

  func release(_ useToken: MetalResidentScalarFieldUseToken) async throws {
    try await releaseResourceUse(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
  }

  func release(_ useToken: MetalResidentMaskDataUseToken) async throws {
    try await releaseResourceUse(
      useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
  }

  func release(_ useToken: MetalResidentScalarOverlayDataUseToken) async throws {
    try await releaseResourceUse(useToken.handle.resourceIdentity,
      owner: useToken.residencyIdentity, useIdentity: useToken.useIdentity)
  }

  private func releaseResourceUse(
    _ handle: MetalResidentResourceIdentity,
    owner: MetalVolumeResidencyIdentity, useIdentity: UInt64
  ) async throws {
    let shouldRelease = try finishResourceUse(handle, owner: owner, useIdentity: useIdentity)
    if shouldRelease { try await releaseEvictedEntry(in: handle.slot) }
  }

  // Keep the copied entry (and its buffer) in this synchronous scope. It must
  // die before the async release checks physical ownership or releases a permit.
  private func finishResourceUse(
    _ handle: MetalResidentResourceIdentity,
    owner: MetalVolumeResidencyIdentity, useIdentity: UInt64
  ) throws -> Bool {
    guard owner == residencyIdentity, var current = entries[handle.slot],
      current.handle == handle, current.activeUses.remove(useIdentity) != nil
    else { throw MetalContractError.residentVolumeAccountingMismatch }
    let shouldRelease: Bool
    switch current.state {
    case .resident: shouldRelease = false
    case .evicting: shouldRelease = current.activeUses.isEmpty && !current.releaseStarted
    }
    entries[handle.slot] = current
    return shouldRelease
  }

  private func evictCurrent(
    reason: MetalVolumeEvictionReason,
    expectedHandle: MetalResidentVolumeHandle?
  ) async throws -> MetalVolumeEvictionObservation? {
    try await evictResource(
      in: .volume, reason: reason, expectedHandle: expectedHandle?.resourceIdentity)
  }

  private func evictAll(reason: MetalVolumeEvictionReason) async throws -> [(
    MetalResidentResourceSlot, MetalVolumeEvictionObservation
  )] {
    // Stable order, independent of dictionary randomization. Publication is
    // closed/serialized by the caller before taking this complete key snapshot.
    let slots = entries.keys.sorted { lhs, rhs in
      switch (lhs, rhs) {
      case (.volume, .volume): false
      case (.volume, _): true
      case (_, .volume): false
      case (.scalarField(let a), .scalarField(let b)), (.maskData(let a), .maskData(let b)),
        (.scalarOverlayData(let a), .scalarOverlayData(let b)):
        a.bytes.lexicographicallyPrecedes(b.bytes)
      case (.scalarField, .maskData): true
      case (.maskData, .scalarField): false
      case (.scalarOverlayData, _): false
      case (_, .scalarOverlayData): true
      }
    }
    // Mark the complete captured set before awaiting any borrower. No later
    // slot remains available for new reads while an earlier slot is draining.
    var captured: [(MetalResidentResourceSlot, MetalVolumeEvictionObservation)] = []
    for slot in slots {
      if let transition = try beginEviction(in: slot, reason: reason, expectedHandle: nil) {
        captured.append((slot, transition.observation))
      }
    }
    for (slot, _) in captured {
      // A later slot can finish from its final borrower while an earlier slot
      // waits. Preserve its captured receipt even when it is already released.
      _ = try await evictResource(in: slot, reason: reason, expectedHandle: nil)
    }
    return captured
  }

  private func evictResource(
    in slot: MetalResidentResourceSlot,
    reason: MetalVolumeEvictionReason, expectedHandle: MetalResidentResourceIdentity?
  ) async throws -> MetalVolumeEvictionObservation? {
    guard
      let transition = try beginEviction(in: slot, reason: reason, expectedHandle: expectedHandle)
    else { return nil }
    if transition.shouldRelease {
      try await releaseEvictedEntry(in: slot)
      return transition.observation
    }
    let result = await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<Void, MetalContractError>, Never>) in
      guard var pending = entries[slot] else {
        continuation.resume(returning: .success(()))
        return
      }
      pending.releaseWaiters.append(continuation)
      entries[slot] = pending
    }
    try result.get()
    return transition.observation
  }

  private func beginEviction(
    in slot: MetalResidentResourceSlot,
    reason: MetalVolumeEvictionReason, expectedHandle: MetalResidentResourceIdentity?
  ) throws -> (observation: MetalVolumeEvictionObservation, shouldRelease: Bool)? {
    guard var current = entries[slot] else { return nil }
    if let expectedHandle {
      guard expectedHandle.residencyIdentity == residencyIdentity else {
        throw MetalContractError.residentVolumeForeignHandle
      }
      guard current.handle == expectedHandle else { throw missingOrEvicted(for: expectedHandle) }
    }
    let effectiveReason: MetalVolumeEvictionReason
    switch current.state {
    case .resident:
      current.state = .evicting(reason)
      effectiveReason = reason
      increment(&lifetimeEvictionCount)
    case .evicting(let recorded): effectiveReason = recorded
    }
    let observation = MetalVolumeEvictionObservation(
      reason: effectiveReason,
      requestedBytes: current.permit.footprint.requestedBytes,
      accountedBytes: current.permit.footprint.accountedBytes,
      actualAllocatedBytes: current.actualAllocatedBytes)
    let shouldRelease = current.activeUses.isEmpty && !current.releaseStarted
    entries[slot] = current
    return (observation, shouldRelease)
  }

  private func releaseEvictedEntry(in slot: MetalResidentResourceSlot) async throws {
    guard var releasing = entries[slot] else { return }
    guard case .evicting = releasing.state, releasing.activeUses.isEmpty, !releasing.releaseStarted
    else { return }
    releasing.releaseStarted = true
    releasing.buffer = nil
    entries[slot] = releasing
    do {
      let physicalLifetime = physicalAllocationLifetime.snapshot()
      let retainedBufferCount = entries.values.reduce(0) { $0 + ($1.buffer == nil ? 0 : 1) }
      guard physicalLifetime.liveAllocationCount == retainedBufferCount,
        !physicalLifetime.hasAccountingViolation
      else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      try await ledger.release(releasing.permit)
      guard let current = entries[slot], current.handle == releasing.handle, current.releaseStarted
      else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let waiters = current.releaseWaiters
      entries[slot] = nil
      for waiter in waiters { waiter.resume(returning: .success(())) }
    } catch {
      guard var current = entries[slot], current.handle == releasing.handle else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let waiters = current.releaseWaiters
      current.releaseWaiters = []
      current.releaseStarted = false
      entries[slot] = current
      let refusal = MetalContractError.residentVolumeAccountingMismatch
      for waiter in waiters { waiter.resume(returning: .failure(refusal)) }
      throw refusal
    }
  }

  private func missingOrEvicted(for handle: MetalResidentVolumeHandle) -> MetalContractError {
    missingOrEvicted(for: handle.resourceIdentity)
  }

  private func missingOrEvicted(for handle: MetalResidentResourceIdentity) -> MetalContractError {
    guard handle.residencyIdentity == residencyIdentity else { return .residentVolumeForeignHandle }
    return handle.generation <= issuedGeneration ? .residentVolumeEvicted : .residentVolumeMissing
  }

  private func waitForPublishing() async {
    guard isPublishing else { return }
    await withCheckedContinuation { continuation in
      publishingWaiters.append(continuation)
    }
  }

  private func finishPublishing() {
    isPublishing = false
    let waiters = publishingWaiters
    publishingWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func validate(_ volume: NativeScalarVolume) throws {
    let dimensions = volume.layout.dimensions
    guard dimensions.x >= 2, dimensions.y >= 2, dimensions.z >= 2 else {
      throw MetalContractError.unsupportedVolumeDimensions
    }
  }

  private func validatedSampleCountForPublication(
    _ volume: NativeScalarVolume
  ) throws -> Int {
    if exactlyValidatedVolumeIdentity == volume.contentIdentity {
      return volume.layout.dimensions.voxelCount
    }
    let sampleCount = try validatedCalibratedSampleCount(volume)
    exactlyValidatedVolumeIdentity = volume.contentIdentity
    return sampleCount
  }

  private func validatedCalibratedSampleCount(
    _ volume: NativeScalarVolume
  ) throws -> Int {
    try unsafe forEachCalibratedSample(volume) { _, _ in }
    return volume.layout.dimensions.voxelCount
  }

  /// Wide native samples stay exact in CPU storage. The existing Float GPU
  /// path admits them only when every included calibrated value is exactly
  /// representable; padding remains an excluded sample before conversion.
  private func forEachWideCalibratedSample(
    _ volume: NativeScalarVolume, _ body: (Int, Float) throws -> Void
  ) throws {
    let dimensions = volume.layout.dimensions
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      for y in 0..<dimensions.y {
        for x in 0..<dimensions.x {
          let index = (z * dimensions.y + y) * dimensions.x + x
          if let calibrated = try volume.calibratedIncludedValue(x: x, y: y, z: z) {
            let sample = Float(calibrated)
            guard sample.isFinite else { throw MetalContractError.deviceScalarConversionNotFinite }
            try MetalWideScalarConversion.requireExact(calibrated, converted: sample)
            try body(index, sample)
          } else {
            try body(index, MetalScalarSampleEncoding.excluded)
          }
        }
      }
    }
  }

  @unsafe
  private func forEachCalibratedSample(
    _ volume: NativeScalarVolume,
    _ body: (Int, Float) throws -> Void
  ) throws {
    try unsafe volume.storage.withUnsafeBytes { source in
      switch volume.layout.encoding {
      case .unsignedInteger32, .signedInteger32:
        try forEachWideCalibratedSample(volume, body)
      case .unsignedInteger8:
        try unsafe forEachEightBitCalibratedSample(
          source,
          volume: volume,
          isSigned: false,
          body
        )
      case .signedInteger8:
        try unsafe forEachEightBitCalibratedSample(
          source,
          volume: volume,
          isSigned: true,
          body
        )
      case .unsignedInteger16:
        try unsafe forEachSixteenBitCalibratedSample(
          source,
          volume: volume,
          isSigned: false,
          body
        )
      case .signedInteger16:
        try unsafe forEachSixteenBitCalibratedSample(
          source,
          volume: volume,
          isSigned: true,
          body
        )
      }
    }
  }

  private func modeledResidentRequestedBytes(
    sampleCount: Int
  ) throws -> UInt64 {
    let byteCount = try checkedByteCount(
      count: sampleCount,
      stride: MemoryLayout<Float>.stride
    )
    return try modeledResidentBytes(
      byteCount: byteCount,
      granularity: ledger.budget.allocationGranularityBytes
    )
  }

  private func modeledResidentBytes(
    byteCount: Int,
    granularity: UInt64
  ) throws -> UInt64 {
    let model = device.heapBufferSizeAndAlign(
      length: byteCount,
      options: .storageModeShared
    )
    guard let size = UInt64(exactly: model.size) else {
      throw MetalContractError.resourceSizeOverflow
    }
    return try MetalVolumeExecutor.roundedAllocationBytes(
      size,
      granularity: granularity
    )
  }

  private func makeReservationIdentity(
    volumeIdentity: VoxeliaDigest,
    generation: UInt64
  ) throws -> ResourceReservationIdentity {
    var payload = residencyIdentity.digest.bytes
    payload.append(contentsOf: volumeIdentity.bytes)
    for shift in stride(from: 0, to: 64, by: 8) {
      payload.append(UInt8(truncatingIfNeeded: generation >> UInt64(shift)))
    }
    return try ResourceReservationIdentity(
      opaqueIdentity: VoxeliaOpaqueIdentity(
        domain: try VoxeliaDigestDomain("voxelia.metal.resident-volume-reservation.v1"),
        canonicalPayload: payload
      )
    )
  }

  private func checkedByteCount(count: Int, stride: Int) throws -> Int {
    let (value, overflow) = count.multipliedReportingOverflow(by: stride)
    guard !overflow, value > 0 else { throw MetalContractError.resourceSizeOverflow }
    return value
  }

  private struct CreatedResidentBuffer {
    let buffer: MetalResidentBufferBox
    let actualAllocatedBytes: UInt64
  }

  @unsafe
  private func makeResidentBuffer(
    _ volume: NativeScalarVolume,
    sampleCount: Int,
    gradientFieldFilter: RenderGradientFieldFilter,
    maximumAccountedBytes: UInt64
  ) throws -> CreatedResidentBuffer {
    let storedCount = try MetalGradientField.storedSampleCount(sampleCount, filter: gradientFieldFilter)
    let byteCount = try checkedByteCount(
      count: storedCount,
      stride: MemoryLayout<Float>.stride
    )
    guard
      let buffer = device.makeBuffer(
        length: byteCount,
        options: .storageModeShared
      )
    else {
      throw MetalContractError.resourceAllocationFailed
    }
    let trackedBuffer = MetalResidentBufferBox(
      buffer: buffer,
      lifetimeProbe: physicalAllocationLifetime
    )
    #if DEBUG
      residentBufferDidAllocate?()
    #endif
    guard let actualAllocatedBytes = UInt64(exactly: trackedBuffer.buffer.allocatedSize),
          actualAllocatedBytes <= maximumAccountedBytes else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    let destination = unsafe trackedBuffer.buffer.contents().bindMemory(
      to: Float.self,
      capacity: storedCount
    )
    try unsafe encodeResidentSamples(
      volume,
      into: UnsafeMutableBufferPointer(start: destination, count: sampleCount)
    )
    if gradientFieldFilter != .none {
      try unsafe MetalGradientField.prepare(
        samples: UnsafeMutableBufferPointer(start: destination, count: storedCount),
        dimensions: volume.layout.dimensions,
        filter: gradientFieldFilter
      )
    }
    return CreatedResidentBuffer(
      buffer: trackedBuffer,
      actualAllocatedBytes: actualAllocatedBytes
    )
  }

  @unsafe
  private func encodeResidentSamples(
    _ volume: NativeScalarVolume,
    into destination: UnsafeMutableBufferPointer<Float>
  ) throws {
    guard destination.count == volume.layout.dimensions.voxelCount else {
      throw MetalContractError.resourceSizeOverflow
    }
    try unsafe forEachCalibratedSample(volume) { index, sample in
      unsafe destination[index] = sample
    }
  }

  @unsafe
  private func forEachEightBitCalibratedSample(
    _ source: UnsafeBufferPointer<UInt8>,
    volume: NativeScalarVolume,
    isSigned: Bool,
    _ body: (Int, Float) throws -> Void
  ) throws {
    let layout = volume.layout
    let dimensions = layout.dimensions
    let bitsStored = volume.significantBits.bitsStored
    let lowBit = UInt16(volume.significantBits.highBit + 1 - bitsStored)
    let mask = UInt16((UInt32(1) << UInt32(bitsStored)) - 1)
    let signBit = isSigned ? (UInt16(1) << UInt16(bitsStored - 1)) : 0
    let signExtendOffset = Int64(1) << Int64(bitsStored)
    let xStride = layout.xStrideBytes
    let yStride = layout.yStrideBytes
    let zStride = layout.zStrideBytes
    let calibration = volume.calibration
    var destinationIndex = 0
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      let zOffset = z * zStride
      for y in 0..<dimensions.y {
        var sourceOffset = zOffset + y * yStride
        for _ in 0..<dimensions.x {
          let raw = unsafe UInt16(source[sourceOffset])
          let stored = decodedStoredInteger(
            raw: (raw >> lowBit) & mask,
            signBit: signBit,
            signExtendOffset: signExtendOffset
          )
          let sample = if volume.storedValueExclusion.excludes(stored) {
            MetalScalarSampleEncoding.excluded
          } else {
            try deviceSample(
              storedValue: stored,
              calibration: calibration
            )
          }
          try body(destinationIndex, sample)
          destinationIndex += 1
          sourceOffset += xStride
        }
      }
    }
  }

  @unsafe
  private func forEachSixteenBitCalibratedSample(
    _ source: UnsafeBufferPointer<UInt8>,
    volume: NativeScalarVolume,
    isSigned: Bool,
    _ body: (Int, Float) throws -> Void
  ) throws {
    let layout = volume.layout
    let dimensions = layout.dimensions
    let bitsStored = volume.significantBits.bitsStored
    let lowBit = UInt16(volume.significantBits.highBit + 1 - bitsStored)
    let mask = UInt16((UInt32(1) << UInt32(bitsStored)) - 1)
    let signBit = isSigned ? (UInt16(1) << UInt16(bitsStored - 1)) : 0
    let signExtendOffset = Int64(1) << Int64(bitsStored)
    let littleEndian = volume.byteOrder == .littleEndian
    let xStride = layout.xStrideBytes
    let yStride = layout.yStrideBytes
    let zStride = layout.zStrideBytes
    let calibration = volume.calibration
    var destinationIndex = 0
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      let zOffset = z * zStride
      for y in 0..<dimensions.y {
        var sourceOffset = zOffset + y * yStride
        for _ in 0..<dimensions.x {
          let first = unsafe UInt16(source[sourceOffset])
          let second = unsafe UInt16(source[sourceOffset + 1])
          let raw = littleEndian ? (first | (second << 8)) : ((first << 8) | second)
          let stored = decodedStoredInteger(
            raw: (raw >> lowBit) & mask,
            signBit: signBit,
            signExtendOffset: signExtendOffset
          )
          let sample = if volume.storedValueExclusion.excludes(stored) {
            MetalScalarSampleEncoding.excluded
          } else {
            try deviceSample(
              storedValue: stored,
              calibration: calibration
            )
          }
          try body(destinationIndex, sample)
          destinationIndex += 1
          sourceOffset += xStride
        }
      }
    }
  }

  @inline(__always)
  private func decodedStoredInteger(
    raw: UInt16,
    signBit: UInt16,
    signExtendOffset: Int64
  ) -> Int64 {
    guard raw & signBit != 0 else { return Int64(raw) }
    return Int64(raw) - signExtendOffset
  }

  @inline(__always)
  private func deviceSample(
    storedValue: Int64,
    calibration: LinearCalibration
  ) throws -> Float {
    let sample = Float(try calibration.apply(to: storedValue))
    guard sample.isFinite else {
      throw deviceScalarConversionRefusal()
    }
    return sample
  }

  private func deviceScalarConversionRefusal() -> MetalContractError {
    .deviceScalarConversionNotFinite
  }

  private func increment(_ value: inout UInt64) {
    if value < UInt64.max { value += 1 }
  }
}
