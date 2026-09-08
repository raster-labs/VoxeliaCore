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
      domain: try VoxeliaDigestDomain(gradientFieldFilter == .none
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

/// Bounded, payload-free facts for one single-volume residency. No volume
/// identity or Metal object is published through this snapshot.
public struct MetalVolumeResidencySnapshot: Hashable, Sendable {
  public let residencyIdentity: MetalVolumeResidencyIdentity
  public let ledgerIdentity: ResourceLedgerIdentity
  public let state: MetalVolumeResidencyState
  public let residentVolumeCount: Int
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
          liveAllocationCount <= Int.max - allocationCount else {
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

/// Single-volume, session-scoped Metal residency. The actor owns both the
/// opaque GPU allocation and its exact ledger permit until deterministic
/// eviction or close.
public actor MetalVolumeResidency {
  public nonisolated let residencyIdentity: MetalVolumeResidencyIdentity
  public nonisolated let ledgerIdentity: ResourceLedgerIdentity

  private enum EntryState {
    case resident
    case evicting(MetalVolumeEvictionReason)
  }

  private struct Entry {
    let handle: MetalResidentVolumeHandle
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
  private var entry: Entry?
  private var issuedGeneration: UInt64 = 0
  private var useSequence: UInt64 = 0
  private var isClosed = false
  private var isPublishing = false
  private var publishingWaiters: [CheckedContinuation<Void, Never>] = []
  private var exactlyValidatedVolumeIdentity: VoxeliaDigest?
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
    guard !isPublishing else { throw MetalContractError.residentVolumeDuplicate }
    isPublishing = true
    var unownedPermit: ResourceReservationPermit?
    do {
      if let currentVolumeIdentity = entry?.handle.volumeIdentity {
        guard (currentVolumeIdentity != volume.contentIdentity
        || entry?.handle.gradientFieldFilter != gradientFieldFilter),
              replacementPolicy == .replaceExisting else {
          throw MetalContractError.residentVolumeDuplicate
        }
        _ = try await evictCurrent(reason: .replacement, expectedHandle: nil)
      }
      guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
      try validate(volume)
      let sampleCount = try validatedSampleCountForPublication(volume)
      try Task.checkCancellation()
      let storedCount = try MetalGradientField.storedSampleCount(sampleCount, filter: gradientFieldFilter)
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
        handle: handle,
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
        permit.footprint.accountedBytes
      )
      highWaterActualBytes = max(
        highWaterActualBytes,
        created.actualAllocatedBytes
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

  /// Returns the exact device-specific footprint for an initial publication
  /// without allocating a Metal resource or creating a ledger reservation.
  func preflight(
    _ volume: NativeScalarVolume,
    additionalRequestedBytes: UInt64? = nil,
    gradientFieldFilter: RenderGradientFieldFilter = .none
  ) async throws -> [ResourceFootprint] {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, entry == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    try validate(volume)
    let sampleCount = try validatedCalibratedSampleCount(volume)
    exactlyValidatedVolumeIdentity = volume.contentIdentity
    let storedCount = try MetalGradientField.storedSampleCount(sampleCount, filter: gradientFieldFilter)
    let volumeRequestedBytes = try modeledResidentRequestedBytes(sampleCount: storedCount)
    let requests = if let additionalRequestedBytes {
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
            StorageContractError.invalidResourceFootprint {
      throw MetalContractError.resourceSizeOverflow
    }
    try Task.checkCancellation()
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing, entry == nil else {
      throw MetalContractError.residentVolumeDuplicate
    }
    return footprints
  }

  public func clear(
    _ handle: MetalResidentVolumeHandle
  ) async throws -> MetalVolumeEvictionObservation {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing else { throw MetalContractError.residentVolumeDuplicate }
    guard let observation = try await evictCurrent(
      reason: .explicitClear,
      expectedHandle: handle
    ) else {
      throw missingOrEvicted(for: handle)
    }
    return observation
  }

  public func evictForMemoryPressure() async throws -> MetalVolumeEvictionObservation? {
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard !isPublishing else { throw MetalContractError.residentVolumeDuplicate }
    return try await evictCurrent(reason: .memoryPressure, expectedHandle: nil)
  }

  @discardableResult
  public func close() async throws -> MetalVolumeEvictionObservation? {
    if isClosed {
      if isPublishing { await waitForPublishing() }
      if entry != nil {
        return try await evictCurrent(reason: .sessionClosed, expectedHandle: nil)
      }
      return nil
    }
    isClosed = true
    if isPublishing { await waitForPublishing() }
    return try await evictCurrent(reason: .sessionClosed, expectedHandle: nil)
  }

  public func snapshot() -> MetalVolumeResidencySnapshot {
    let physicalLifetime = physicalAllocationLifetime.snapshot()
    let state: MetalVolumeResidencyState
    if isClosed {
      state = .closed
    } else if let entry {
      switch entry.state {
      case .resident: state = .resident
      case .evicting: state = .evicting
      }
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
      activeUseCount: entry?.activeUses.count ?? 0,
      requestedResidentBytes: entry?.permit.footprint.requestedBytes ?? 0,
      accountedResidentBytes: entry?.permit.footprint.accountedBytes ?? 0,
      actualResidentBytes: entry?.buffer == nil ? 0 : entry?.actualAllocatedBytes ?? 0,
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
    guard !isClosed else { throw MetalContractError.residentVolumeSessionClosed }
    guard handle.residencyIdentity == residencyIdentity else {
      throw MetalContractError.residentVolumeForeignHandle
    }
    guard handle.deviceRegistryID == device.registryID,
          expectedDeviceRegistryID == device.registryID else {
      throw MetalContractError.residentVolumeDeviceMismatch
    }
    guard expectedLedgerIdentity == ledgerIdentity else {
      throw MetalContractError.residentVolumeForeignHandle
    }
    guard var current = entry else { throw missingOrEvicted(for: handle) }
    guard current.handle == handle else { throw missingOrEvicted(for: handle) }
    guard case .resident = current.state else {
      throw MetalContractError.residentVolumeEvicted
    }
    guard current.buffer != nil else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    guard handle.volumeIdentity == expectedVolumeIdentity else {
      throw MetalContractError.residentVolumeContentMismatch
    }
    let (nextUse, overflow) = useSequence.addingReportingOverflow(1)
    guard !overflow else { throw MetalContractError.resourceSizeOverflow }
    useSequence = nextUse
    current.activeUses.insert(nextUse)
    entry = current
    increment(&lifetimeReuseCount)
    return MetalResidentVolumeUseToken(
      residencyIdentity: residencyIdentity,
      handle: handle,
      useIdentity: nextUse
    )
  }

  func borrow(
    _ useToken: MetalResidentVolumeUseToken
  ) throws -> MetalResidentVolumeLease {
    guard useToken.residencyIdentity == residencyIdentity,
          let current = entry,
          current.handle == useToken.handle,
          current.activeUses.contains(useToken.useIdentity),
          let buffer = current.buffer else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    return MetalResidentVolumeLease(
      useToken: useToken,
      buffer: buffer,
      actualAllocatedBytes: current.actualAllocatedBytes
    )
  }

  func release(_ useToken: MetalResidentVolumeUseToken) async throws {
    let shouldRelease = try finishUse(useToken)
    if shouldRelease {
      try await releaseEvictedEntry()
    }
  }

  private func finishUse(
    _ useToken: MetalResidentVolumeUseToken
  ) throws -> Bool {
    guard useToken.residencyIdentity == residencyIdentity,
          var current = entry,
          current.handle == useToken.handle,
          current.activeUses.remove(useToken.useIdentity) != nil else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    let shouldRelease: Bool
    switch current.state {
    case .resident:
      shouldRelease = false
    case .evicting:
      shouldRelease = current.activeUses.isEmpty && !current.releaseStarted
    }
    entry = current
    return shouldRelease
  }

  private func evictCurrent(
    reason: MetalVolumeEvictionReason,
    expectedHandle: MetalResidentVolumeHandle?
  ) async throws -> MetalVolumeEvictionObservation? {
    guard let transition = try beginEviction(
      reason: reason,
      expectedHandle: expectedHandle
    ) else { return nil }
    if transition.shouldRelease {
      try await releaseEvictedEntry()
      return transition.observation
    }
    let result = await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<Void, MetalContractError>, Never>) in
      guard var pending = entry else {
        continuation.resume(returning: .success(()))
        return
      }
      pending.releaseWaiters.append(continuation)
      entry = pending
    }
    try result.get()
    return transition.observation
  }

  private func beginEviction(
    reason: MetalVolumeEvictionReason,
    expectedHandle: MetalResidentVolumeHandle?
  ) throws -> (
    observation: MetalVolumeEvictionObservation,
    shouldRelease: Bool
  )? {
    guard var current = entry else { return nil }
    if let expectedHandle {
      guard expectedHandle.residencyIdentity == residencyIdentity else {
        throw MetalContractError.residentVolumeForeignHandle
      }
      guard current.handle == expectedHandle else {
        throw missingOrEvicted(for: expectedHandle)
      }
    }
    let effectiveReason: MetalVolumeEvictionReason
    switch current.state {
    case .resident:
      current.state = .evicting(reason)
      effectiveReason = reason
      increment(&lifetimeEvictionCount)
    case .evicting(let recorded):
      effectiveReason = recorded
    }
    let observation = MetalVolumeEvictionObservation(
      reason: effectiveReason,
      requestedBytes: current.permit.footprint.requestedBytes,
      accountedBytes: current.permit.footprint.accountedBytes,
      actualAllocatedBytes: current.actualAllocatedBytes
    )
    let shouldRelease = current.activeUses.isEmpty && !current.releaseStarted
    entry = current
    return (observation, shouldRelease)
  }

  private func releaseEvictedEntry() async throws {
    guard var releasing = entry else { return }
    guard case .evicting = releasing.state,
          releasing.activeUses.isEmpty,
          !releasing.releaseStarted else { return }
    releasing.releaseStarted = true
    releasing.buffer = nil
    entry = releasing
    do {
      let physicalLifetime = physicalAllocationLifetime.snapshot()
      guard physicalLifetime.liveAllocationCount == 0,
            !physicalLifetime.hasAccountingViolation else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      try await ledger.release(releasing.permit)
      guard let current = entry,
            current.handle == releasing.handle,
            current.releaseStarted else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let waiters = current.releaseWaiters
      entry = nil
      for waiter in waiters { waiter.resume(returning: .success(())) }
    } catch {
      guard var current = entry, current.handle == releasing.handle else {
        throw MetalContractError.residentVolumeAccountingMismatch
      }
      let waiters = current.releaseWaiters
      current.releaseWaiters = []
      current.releaseStarted = false
      entry = current
      let refusal = MetalContractError.residentVolumeAccountingMismatch
      for waiter in waiters { waiter.resume(returning: .failure(refusal)) }
      throw refusal
    }
  }

  private func missingOrEvicted(
    for handle: MetalResidentVolumeHandle
  ) -> MetalContractError {
    guard handle.residencyIdentity == residencyIdentity else {
      return .residentVolumeForeignHandle
    }
    return handle.generation <= issuedGeneration
      ? .residentVolumeEvicted
      : .residentVolumeMissing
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
    let lowBit = volume.significantBits.highBit + 1 - volume.significantBits.bitsStored
    let mask = UInt16((UInt32(1) << UInt32(volume.significantBits.bitsStored)) - 1)
    var destinationIndex = 0
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      for y in 0..<dimensions.y {
        var sourceOffset = z * layout.zStrideBytes + y * layout.yStrideBytes
        for _ in 0..<dimensions.x {
          let raw = unsafe UInt16(source[sourceOffset])
          let stored = decodedStoredInteger(
            raw: (raw >> UInt16(lowBit)) & mask,
            bitsStored: volume.significantBits.bitsStored,
            isSigned: isSigned
          )
          let sample = if volume.storedValueExclusion.excludes(stored) {
            MetalScalarSampleEncoding.excluded
          } else {
            try deviceSample(
              storedValue: stored,
              calibration: volume.calibration
            )
          }
          try body(destinationIndex, sample)
          destinationIndex += 1
          sourceOffset += layout.xStrideBytes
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
    let lowBit = volume.significantBits.highBit + 1 - volume.significantBits.bitsStored
    let mask = UInt16((UInt32(1) << UInt32(volume.significantBits.bitsStored)) - 1)
    var destinationIndex = 0
    for z in 0..<dimensions.z {
      try Task.checkCancellation()
      for y in 0..<dimensions.y {
        var sourceOffset = z * layout.zStrideBytes + y * layout.yStrideBytes
        for _ in 0..<dimensions.x {
          let first = unsafe UInt16(source[sourceOffset])
          let second = unsafe UInt16(source[sourceOffset + 1])
          let raw: UInt16
          switch volume.byteOrder {
          case .littleEndian:
            raw = first | (second << 8)
          case .bigEndian:
            raw = (first << 8) | second
          }
          let stored = decodedStoredInteger(
            raw: (raw >> UInt16(lowBit)) & mask,
            bitsStored: volume.significantBits.bitsStored,
            isSigned: isSigned
          )
          let sample = if volume.storedValueExclusion.excludes(stored) {
            MetalScalarSampleEncoding.excluded
          } else {
            try deviceSample(
              storedValue: stored,
              calibration: volume.calibration
            )
          }
          try body(destinationIndex, sample)
          destinationIndex += 1
          sourceOffset += layout.xStrideBytes
        }
      }
    }
  }

  private func decodedStoredInteger(
    raw: UInt16,
    bitsStored: Int,
    isSigned: Bool
  ) -> Int64 {
    guard isSigned else { return Int64(raw) }
    let signBit = UInt16(1) << UInt16(bitsStored - 1)
    guard raw & signBit != 0 else { return Int64(raw) }
    return Int64(raw) - (Int64(1) << Int64(bitsStored))
  }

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
