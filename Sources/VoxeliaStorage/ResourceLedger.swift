// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

public struct ResourceLedgerIdentity: Hashable, Sendable {
  public let digest: VoxeliaDigest

  public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.storage.resource-ledger.v1")
    )
    encoder.append(opaqueIdentity.domain.rawValue)
    encoder.append(opaqueIdentity.digest)
    digest = encoder.finalize()
  }
}

public struct ResourceReservationIdentity: Hashable, Sendable {
  public let digest: VoxeliaDigest

  public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.storage.resource-reservation.v1")
    )
    encoder.append(opaqueIdentity.domain.rawValue)
    encoder.append(opaqueIdentity.digest)
    digest = encoder.finalize()
  }
}

public struct ResourceBudget: Hashable, Sendable {
  public let maximumResidentBytes: UInt64
  public let allocationGranularityBytes: UInt64

  public init(
    maximumResidentBytes: UInt64,
    allocationGranularityBytes: UInt64
  ) throws {
    guard maximumResidentBytes > 0, allocationGranularityBytes > 0 else {
      throw StorageContractError.invalidResourceBudget
    }
    self.maximumResidentBytes = maximumResidentBytes
    self.allocationGranularityBytes = allocationGranularityBytes
  }
}

public struct ResourceFootprint: Hashable, Sendable {
  public let requestedBytes: UInt64
  public let accountedBytes: UInt64

  public init(requestedBytes: UInt64, budget: ResourceBudget) throws {
    guard requestedBytes > 0 else {
      throw StorageContractError.invalidResourceFootprint
    }
    let adjustment = budget.allocationGranularityBytes - 1
    let (adjusted, overflow) = requestedBytes.addingReportingOverflow(adjustment)
    guard !overflow else { throw StorageContractError.resourceFootprintOverflow }
    let pages = adjusted / budget.allocationGranularityBytes
    let (accounted, productOverflow) = pages.multipliedReportingOverflow(
      by: budget.allocationGranularityBytes
    )
    guard !productOverflow else { throw StorageContractError.resourceFootprintOverflow }
    self.requestedBytes = requestedBytes
    accountedBytes = accounted
  }
}

public struct ResourceReservationPermit: Hashable, Sendable {
  public let ledgerIdentity: ResourceLedgerIdentity
  public let reservationIdentity: ResourceReservationIdentity
  public let sequence: UInt64
  public let footprint: ResourceFootprint
  public let contentIdentity: VoxeliaDigest

  fileprivate init(
    ledgerIdentity: ResourceLedgerIdentity,
    reservationIdentity: ResourceReservationIdentity,
    sequence: UInt64,
    footprint: ResourceFootprint
  ) throws {
    self.ledgerIdentity = ledgerIdentity
    self.reservationIdentity = reservationIdentity
    self.sequence = sequence
    self.footprint = footprint
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.storage.resource-permit.v1")
    )
    encoder.append(ledgerIdentity.digest)
    encoder.append(reservationIdentity.digest)
    encoder.append(sequence)
    encoder.append(footprint.requestedBytes)
    encoder.append(footprint.accountedBytes)
    contentIdentity = encoder.finalize()
  }
}

public struct ResourceLedgerSnapshot: Hashable, Sendable {
  public let ledgerIdentity: ResourceLedgerIdentity
  public let budget: ResourceBudget
  public let activeReservationCount: Int
  public let residentBytes: UInt64
  public let highWaterBytes: UInt64
  public let cumulativeReservedBytes: UInt64
  public let cumulativeReleasedBytes: UInt64
  public let lifetimeReservationCount: UInt64
}

/// Exact, bounded resource accounting. This actor models admission and
/// teardown; it never allocates a backend resource itself.
public actor BoundedResourceLedger {
  public nonisolated let ledgerIdentity: ResourceLedgerIdentity
  public nonisolated let budget: ResourceBudget

  private var active: [ResourceReservationIdentity: ResourceReservationPermit] = [:]
  private var residentBytes: UInt64 = 0
  private var highWaterBytes: UInt64 = 0
  private var cumulativeReservedBytes: UInt64 = 0
  private var cumulativeReleasedBytes: UInt64 = 0
  private var sequence: UInt64 = 0

  public init(ledgerIdentity: ResourceLedgerIdentity, budget: ResourceBudget) {
    self.ledgerIdentity = ledgerIdentity
    self.budget = budget
  }

  /// Computes multiple independently rounded footprints and admits their
  /// combined peak without creating reservations or changing any counter.
  package func preflight(requestedBytes: [UInt64]) throws -> [ResourceFootprint] {
    var footprints = [ResourceFootprint]()
    footprints.reserveCapacity(requestedBytes.count)
    var combinedAccountedBytes: UInt64 = 0
    for requested in requestedBytes {
      let footprint = try ResourceFootprint(requestedBytes: requested, budget: budget)
      let (next, overflow) = combinedAccountedBytes.addingReportingOverflow(
        footprint.accountedBytes
      )
      guard !overflow else { throw StorageContractError.resourceAccountingOverflow }
      footprints.append(footprint)
      combinedAccountedBytes = next
    }
    let available = budget.maximumResidentBytes - residentBytes
    guard combinedAccountedBytes <= available else {
      throw StorageContractError.resourceBudgetExceeded(
        requested: combinedAccountedBytes,
        available: available
      )
    }
    return footprints
  }

  public func reserve(
    _ reservationIdentity: ResourceReservationIdentity,
    requestedBytes: UInt64
  ) throws -> ResourceReservationPermit {
    guard active[reservationIdentity] == nil else {
      throw StorageContractError.resourceReservationAlreadyActive
    }
    let footprint = try admissibleFootprint(requestedBytes: requestedBytes)
    let (nextSequence, sequenceOverflow) = sequence.addingReportingOverflow(1)
    let (nextResident, residentOverflow) = residentBytes.addingReportingOverflow(
      footprint.accountedBytes
    )
    let (nextReserved, reservedOverflow) = cumulativeReservedBytes.addingReportingOverflow(
      footprint.accountedBytes
    )
    guard !sequenceOverflow, !residentOverflow, !reservedOverflow else {
      throw StorageContractError.resourceAccountingOverflow
    }
    let permit = try ResourceReservationPermit(
      ledgerIdentity: ledgerIdentity,
      reservationIdentity: reservationIdentity,
      sequence: nextSequence,
      footprint: footprint
    )
    sequence = nextSequence
    residentBytes = nextResident
    cumulativeReservedBytes = nextReserved
    highWaterBytes = max(highWaterBytes, residentBytes)
    active[reservationIdentity] = permit
    return permit
  }

  public func release(_ permit: ResourceReservationPermit) throws {
    guard permit.ledgerIdentity == ledgerIdentity else {
      throw StorageContractError.resourceLedgerIdentityMismatch
    }
    guard let recorded = active[permit.reservationIdentity] else {
      throw StorageContractError.resourceReservationNotActive
    }
    guard recorded == permit else {
      throw StorageContractError.resourcePermitMismatch
    }
    let (nextReleased, overflow) = cumulativeReleasedBytes.addingReportingOverflow(
      permit.footprint.accountedBytes
    )
    guard !overflow, permit.footprint.accountedBytes <= residentBytes else {
      throw StorageContractError.resourceAccountingOverflow
    }
    residentBytes -= permit.footprint.accountedBytes
    cumulativeReleasedBytes = nextReleased
    active.removeValue(forKey: permit.reservationIdentity)
  }

  public func snapshot() -> ResourceLedgerSnapshot {
    ResourceLedgerSnapshot(
      ledgerIdentity: ledgerIdentity,
      budget: budget,
      activeReservationCount: active.count,
      residentBytes: residentBytes,
      highWaterBytes: highWaterBytes,
      cumulativeReservedBytes: cumulativeReservedBytes,
      cumulativeReleasedBytes: cumulativeReleasedBytes,
      lifetimeReservationCount: sequence
    )
  }

  private func admissibleFootprint(
    requestedBytes: UInt64
  ) throws -> ResourceFootprint {
    let footprint = try ResourceFootprint(requestedBytes: requestedBytes, budget: budget)
    let available = budget.maximumResidentBytes - residentBytes
    guard footprint.accountedBytes <= available else {
      throw StorageContractError.resourceBudgetExceeded(
        requested: footprint.accountedBytes,
        available: available
      )
    }
    return footprint
  }
}
