// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaExecution
import VoxeliaRendering
import VoxeliaStorage

@Suite("PH08 resource and performance evidence")
struct PH08ResourcePerformanceTests {
  private func opaque(_ domain: String, _ value: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [value]
    )
  }

  private func ledgerID(_ value: UInt8 = 1) throws -> ResourceLedgerIdentity {
    try ResourceLedgerIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph08.ledger.v1", value)
    )
  }

  private func reservationID(_ value: UInt8 = 1) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph08.reservation.v1", value)
    )
  }

  private func session(_ value: UInt8 = 1) throws -> ExecutionSessionIdentity {
    try ExecutionSessionIdentity(
      opaqueIdentity: opaque("voxelia.tests.ph08.session.v1", value)
    )
  }

  @Test("resource footprints round up exactly and refuse malformed arithmetic")
  func exactFootprint() throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 64,
      allocationGranularityBytes: 16
    )
    #expect(try ResourceFootprint(requestedBytes: 1, budget: budget).accountedBytes == 16)
    #expect(try ResourceFootprint(requestedBytes: 16, budget: budget).accountedBytes == 16)
    #expect(try ResourceFootprint(requestedBytes: 17, budget: budget).accountedBytes == 32)
    #expect(throws: StorageContractError.invalidResourceFootprint) {
      try ResourceFootprint(requestedBytes: 0, budget: budget)
    }
    #expect(throws: StorageContractError.resourceFootprintOverflow) {
      try ResourceFootprint(requestedBytes: UInt64.max, budget: budget)
    }
  }

  @Test("resource admission is exact and never silently exceeds budget")
  func exactAdmission() async throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 32,
      allocationGranularityBytes: 16
    )
    let ledger = BoundedResourceLedger(ledgerIdentity: try ledgerID(), budget: budget)
    _ = try await ledger.reserve(reservationID(1), requestedBytes: 1)
    _ = try await ledger.reserve(reservationID(2), requestedBytes: 16)
    await #expect(
      throws: StorageContractError.resourceBudgetExceeded(
        requested: 16,
        available: 0
      )
    ) {
      try await ledger.reserve(reservationID(3), requestedBytes: 1)
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.residentBytes == 32)
    #expect(snapshot.highWaterBytes == 32)
  }

  @Test("reservation identity cannot overlap and permits are authority-bound")
  func reservationAuthority() async throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 64,
      allocationGranularityBytes: 16
    )
    let first = BoundedResourceLedger(ledgerIdentity: try ledgerID(1), budget: budget)
    let second = BoundedResourceLedger(ledgerIdentity: try ledgerID(2), budget: budget)
    let identity = try reservationID()
    let permit = try await first.reserve(identity, requestedBytes: 1)
    await #expect(throws: StorageContractError.resourceReservationAlreadyActive) {
      try await first.reserve(identity, requestedBytes: 1)
    }
    await #expect(throws: StorageContractError.resourceLedgerIdentityMismatch) {
      try await second.release(permit)
    }
  }

  @Test("released permits cannot affect later reservations with the same identity")
  func stalePermit() async throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 64,
      allocationGranularityBytes: 16
    )
    let ledger = BoundedResourceLedger(ledgerIdentity: try ledgerID(), budget: budget)
    let identity = try reservationID()
    let first = try await ledger.reserve(identity, requestedBytes: 1)
    try await ledger.release(first)
    let second = try await ledger.reserve(identity, requestedBytes: 1)
    #expect(first.sequence != second.sequence)
    await #expect(throws: StorageContractError.resourcePermitMismatch) {
      try await ledger.release(first)
    }
    try await ledger.release(second)
  }

  @Test("allocation and teardown soak returns to zero without unbounded history")
  func teardownSoak() async throws {
    let budget = try ResourceBudget(
      maximumResidentBytes: 4_096,
      allocationGranularityBytes: 16
    )
    let ledger = BoundedResourceLedger(ledgerIdentity: try ledgerID(), budget: budget)
    for cycle in 0..<1_000 {
      let identity = try reservationID(UInt8(truncatingIfNeeded: cycle))
      let permit = try await ledger.reserve(identity, requestedBytes: 17)
      try await ledger.release(permit)
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.activeReservationCount == 0)
    #expect(snapshot.residentBytes == 0)
    #expect(snapshot.highWaterBytes == 32)
    #expect(snapshot.cumulativeReservedBytes == 32_000)
    #expect(snapshot.cumulativeReleasedBytes == 32_000)
    #expect(snapshot.lifetimeReservationCount == 1_000)
  }

  @Test("performance samples derive exact execution and first-visible durations")
  func exactDurations() throws {
    let sample = try RenderPerformanceSample(
      sessionIdentity: session(),
      generation: ExecutionGeneration(1),
      submittedInstant: RenderObservationInstant(nanoseconds: 10),
      completedInstant: RenderObservationInstant(nanoseconds: 30),
      presentedInstant: RenderObservationInstant(nanoseconds: 45)
    )
    #expect(sample.executionDuration.nanoseconds == 20)
    #expect(sample.firstVisibleDuration?.nanoseconds == 35)
    #expect(throws: RenderingContractError.invalidPerformanceChronology) {
      try RenderPerformanceSample(
        sessionIdentity: session(),
        generation: ExecutionGeneration(1),
        submittedInstant: RenderObservationInstant(nanoseconds: 30),
        completedInstant: RenderObservationInstant(nanoseconds: 30),
        presentedInstant: nil
      )
    }
  }

  @Test("nearest-rank P50 P95 and P99 are deterministic")
  func exactDistribution() throws {
    let durations = try (1...100).map {
      try RenderPolicyDuration(nanoseconds: UInt64($0))
    }
    let result = try RenderDurationDistribution.analyze(durations.reversed())
    #expect(result.minimum.nanoseconds == 1)
    #expect(result.p50.nanoseconds == 50)
    #expect(result.p95.nanoseconds == 95)
    #expect(result.p99.nanoseconds == 99)
    #expect(result.maximum.nanoseconds == 100)
  }

  @Test("performance runs require one session ordered generations and presentation")
  func runAuthority() throws {
    let valid = try samples(count: 3)
    let run = try RenderPerformanceRun.analyze(valid, minimumSampleCount: 3)
    #expect(run.sampleCount == 3)
    #expect(run.execution.p50.nanoseconds == 10)
    #expect(run.firstVisible.p50.nanoseconds == 20)
    #expect(
      throws: RenderingContractError.insufficientPerformanceSamples(
        required: 4,
        observed: 3
      )
    ) {
      try RenderPerformanceRun.analyze(valid, minimumSampleCount: 4)
    }
    let missing = try RenderPerformanceSample(
      sessionIdentity: session(),
      generation: ExecutionGeneration(4),
      submittedInstant: RenderObservationInstant(nanoseconds: 40),
      completedInstant: RenderObservationInstant(nanoseconds: 50),
      presentedInstant: nil
    )
    #expect(throws: RenderingContractError.missingPresentedPerformanceSample) {
      try RenderPerformanceRun.analyze(valid + [missing], minimumSampleCount: 4)
    }
  }

  @Test("PH08 refusal identities remain a stable post-PH12 prefix")
  func refusalRegistries() {
    #expect(StorageRefusalRegistry.all.count == 12)
    #expect(StorageRefusalRegistry.all[2].code == "VOX-STO-003")
    #expect(StorageRefusalRegistry.all.last?.code == "VOX-STO-012")
    #expect(RenderingRefusalRegistry.all.count == 50)
    #expect(RenderingRefusalRegistry.all[40].code == "VOX-REN-041")
    #expect(RenderingRefusalRegistry.all[44].code == "VOX-REN-045")
    #expect(RenderingRefusalRegistry.all.last?.code == "VOX-REN-050")
  }

  private func samples(count: Int) throws -> [RenderPerformanceSample] {
    try (1...count).map { value in
      let base = UInt64(value * 100)
      return try RenderPerformanceSample(
        sessionIdentity: session(),
        generation: ExecutionGeneration(UInt64(value)),
        submittedInstant: RenderObservationInstant(nanoseconds: base),
        completedInstant: RenderObservationInstant(nanoseconds: base + 10),
        presentedInstant: RenderObservationInstant(nanoseconds: base + 20)
      )
    }
  }
}
