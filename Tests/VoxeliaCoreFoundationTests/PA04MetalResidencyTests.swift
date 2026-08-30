// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PA04 persistent Metal volume residency", .serialized)
struct PA04MetalResidencyTests {
  private func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private func ledger(
    _ byte: UInt8,
    maximumBytes: UInt64 = 16 * 1_024 * 1_024,
    granularity: UInt64 = 16 * 1_024
  ) throws -> BoundedResourceLedger {
    BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.residency-ledger.v1", byte)
      ),
      budget: try ResourceBudget(
        maximumResidentBytes: maximumBytes,
        allocationGranularityBytes: granularity
      )
    )
  }

  private func residencyIdentity(_ byte: UInt8) throws -> MetalVolumeResidencyIdentity {
    try MetalVolumeResidencyIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.residency.v1", byte)
    )
  }

  private func reservation(_ byte: UInt8) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.frame-reservation.v1", byte)
    )
  }

  private func volume(_ seed: UInt8) throws -> NativeScalarVolume {
    var values = [UInt8]()
    values.reserveCapacity(8 * 8 * 8)
    for index in 0..<(8 * 8 * 8) {
      values.append(UInt8(truncatingIfNeeded: index &+ Int(seed)))
    }
    return try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
  }

  private func borrowedActualBytes(
    from residency: MetalVolumeResidency,
    useToken: MetalResidentVolumeUseToken
  ) async throws -> UInt64 {
    let lease = try await residency.borrow(useToken)
    return lease.actualAllocatedBytes
  }

  private func request(
    volume: NativeScalarVolume,
    cameraOffset: Double,
    transferOffset: Double = 0
  ) throws -> RenderRequest {
    let viewport = try RenderViewport(columns: 8, rows: 8)
    let camera = try ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(x: cameraOffset, y: 0, z: -0.5),
      columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
      rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
      viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
      columnSpacing: 1,
      rowSpacing: 1,
      depth: 8
    )
    return try RenderRequest(
      scene: RenderScene(
        volume: volume,
        camera: camera,
        transferFunction: RenderTransferFunction(controlPoints: [
          RenderTransferControlPoint(
            scalar: 0,
            value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
          ),
          RenderTransferControlPoint(
            scalar: 255,
            value: RenderLinearRGBA(
              red: 1,
              green: 0.5 + transferOffset,
              blue: 0.25,
              opacity: 1
            )
          ),
        ]),
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      ),
      viewport: viewport,
      quality: RenderQualityCommitment(
        sampleStepLength: 1,
        referenceSampleLength: 1,
        maximumPixelCount: UInt64(viewport.pixelCount),
        maximumSamplesPerRay: 8,
        maximumTotalSamples: UInt64(viewport.pixelCount * 8)
      ),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
  }

  @Test("one publication owns one exact permit across repeated leases")
  func exactPersistentAccounting() async throws {
    let executor = try MetalVolumeExecutor()
    let resourceLedger = try ledger(1)
    let identity = try residencyIdentity(1)
    let residency = await executor.makeVolumeResidency(
      identity: identity,
      ledger: resourceLedger
    )
    let source = try volume(1)
    let handle = try await residency.publish(source)

    for _ in 0..<8 {
      let useToken = try await residency.acquire(
        handle,
        expectedVolumeIdentity: source.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: resourceLedger.ledgerIdentity
      )
      #expect(
        try await borrowedActualBytes(from: residency, useToken: useToken)
          == (await residency.snapshot()).actualResidentBytes
      )
      try await residency.release(useToken)
    }

    let resident = await residency.snapshot()
    let admitted = await resourceLedger.snapshot()
    #expect(resident.state == .resident)
    #expect(resident.residentVolumeCount == 1)
    #expect(resident.activeUseCount == 0)
    #expect(resident.lifetimePublicationCount == 1)
    #expect(resident.lifetimeReuseCount == 8)
    #expect(resident.livePhysicalAllocationCount == 1)
    #expect(resident.highWaterPhysicalAllocationCount == 1)
    #expect(resident.lifetimePhysicalAllocationCount == 1)
    #expect(resident.lifetimePhysicalReleaseCount == 0)
    #expect(!resident.physicalAllocationAccountingViolation)
    #expect(resident.requestedResidentBytes == resident.accountedResidentBytes)
    #expect(resident.accountedResidentBytes >= resident.actualResidentBytes)
    #expect(admitted.activeReservationCount == 1)
    #expect(admitted.lifetimeReservationCount == 1)
    #expect(admitted.residentBytes == resident.accountedResidentBytes)

    let eviction = try await residency.clear(handle)
    #expect(eviction.reason == .explicitClear)
    let cleared = await residency.snapshot()
    let released = await resourceLedger.snapshot()
    #expect(cleared.state == .empty)
    #expect(cleared.residentVolumeCount == 0)
    #expect(cleared.actualResidentBytes == 0)
    #expect(cleared.livePhysicalAllocationCount == 0)
    #expect(cleared.lifetimePhysicalAllocationCount == 1)
    #expect(cleared.lifetimePhysicalReleaseCount == 1)
    #expect(!cleared.physicalAllocationAccountingViolation)
    #expect(cleared.lifetimeEvictionCount == 1)
    #expect(released.activeReservationCount == 0)
    #expect(released.residentBytes == 0)
    #expect(released.cumulativeReservedBytes == released.cumulativeReleasedBytes)
  }

  @Test("replacement eviction ends old physical ownership before accounting release")
  func replacementEvictionLifetimeOrdering() async throws {
    let executor = try MetalVolumeExecutor()
    let resourceLedger = try ledger(7)
    let residency = await executor.makeVolumeResidency(
      identity: try residencyIdentity(7),
      ledger: resourceLedger
    )
    let firstVolume = try volume(8)
    let firstHandle = try await residency.publish(firstVolume)
    let useToken = try await residency.acquire(
      firstHandle,
      expectedVolumeIdentity: firstVolume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: resourceLedger.ledgerIdentity
    )
    _ = try await borrowedActualBytes(from: residency, useToken: useToken)

    let secondVolume = try volume(9)
    let replacement = Task {
      try await residency.publish(
        secondVolume,
        replacementPolicy: .replaceExisting
      )
    }
    var evicting = await residency.snapshot()
    for _ in 0..<100 where evicting.state != .evicting {
      await Task.yield()
      evicting = await residency.snapshot()
    }
    #expect(evicting.state == .evicting)
    #expect(evicting.activeUseCount == 1)
    #expect(evicting.livePhysicalAllocationCount == 1)
    #expect((await resourceLedger.snapshot()).activeReservationCount == 1)

    try await residency.release(useToken)
    let replacementHandle = try await replacement.value
    let replaced = await residency.snapshot()
    let replacementAccounting = await resourceLedger.snapshot()
    #expect(replacementHandle != firstHandle)
    #expect(replaced.state == .resident)
    #expect(replaced.livePhysicalAllocationCount == 1)
    #expect(replaced.highWaterPhysicalAllocationCount == 1)
    #expect(replaced.lifetimePhysicalAllocationCount == 2)
    #expect(replaced.lifetimePhysicalReleaseCount == 1)
    #expect(!replaced.physicalAllocationAccountingViolation)
    #expect(replacementAccounting.activeReservationCount == 1)
    #expect(replacementAccounting.lifetimeReservationCount == 2)
    #expect(replacementAccounting.residentBytes == replaced.accountedResidentBytes)

    _ = try await residency.clear(replacementHandle)
    let released = await residency.snapshot()
    let finalAccounting = await resourceLedger.snapshot()
    #expect(released.livePhysicalAllocationCount == 0)
    #expect(released.lifetimePhysicalAllocationCount == 2)
    #expect(released.lifetimePhysicalReleaseCount == 2)
    #expect(!released.physicalAllocationAccountingViolation)
    #expect(finalAccounting.activeReservationCount == 0)
    #expect(finalAccounting.residentBytes == 0)
    #expect(
      finalAccounting.cumulativeReservedBytes
        == finalAccounting.cumulativeReleasedBytes
    )
  }

  @Test("foreign evicted missing duplicate budget device content and closed states refuse")
  func stableRefusals() async throws {
    let executor = try MetalVolumeExecutor()
    let firstLedger = try ledger(2)
    let firstIdentity = try residencyIdentity(2)
    let first = await executor.makeVolumeResidency(
      identity: firstIdentity,
      ledger: firstLedger
    )
    let firstVolume = try volume(2)
    let handle = try await first.publish(firstVolume)

    await #expect(throws: MetalContractError.residentVolumeDuplicate) {
      try await first.publish(firstVolume)
    }

    let secondLedger = try ledger(3)
    let second = await executor.makeVolumeResidency(
      identity: try residencyIdentity(3),
      ledger: secondLedger
    )
    let foreign = try await second.publish(volume(3))
    await #expect(throws: MetalContractError.residentVolumeForeignHandle) {
      try await first.acquire(
        foreign,
        expectedVolumeIdentity: firstVolume.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: firstLedger.ledgerIdentity
      )
    }

    let future = try MetalResidentVolumeHandle(
      residencyIdentity: firstIdentity,
      volumeIdentity: firstVolume.contentIdentity,
      generation: handle.generation + 100,
      deviceRegistryID: executor.deviceRegistryID
    )
    await #expect(throws: MetalContractError.residentVolumeMissing) {
      try await first.acquire(
        future,
        expectedVolumeIdentity: firstVolume.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: firstLedger.ledgerIdentity
      )
    }

    let wrongDevice = try MetalResidentVolumeHandle(
      residencyIdentity: firstIdentity,
      volumeIdentity: firstVolume.contentIdentity,
      generation: handle.generation,
      deviceRegistryID: executor.deviceRegistryID &+ 1
    )
    await #expect(throws: MetalContractError.residentVolumeDeviceMismatch) {
      try await first.acquire(
        wrongDevice,
        expectedVolumeIdentity: firstVolume.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: firstLedger.ledgerIdentity
      )
    }

    await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
      try await first.acquire(
        handle,
        expectedVolumeIdentity: foreign.volumeIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: firstLedger.ledgerIdentity
      )
    }

    _ = try await first.clear(handle)
    await #expect(throws: MetalContractError.residentVolumeEvicted) {
      try await first.acquire(
        handle,
        expectedVolumeIdentity: firstVolume.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: firstLedger.ledgerIdentity
      )
    }

    let smallLedger = try ledger(4, maximumBytes: 1, granularity: 1)
    let bounded = await executor.makeVolumeResidency(
      identity: try residencyIdentity(4),
      ledger: smallLedger
    )
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await bounded.publish(volume(4))
    }
    #expect((await smallLedger.snapshot()).lifetimeReservationCount == 0)

    _ = try await first.close()
    await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
      try await first.publish(firstVolume)
    }
    _ = try await second.close()
    _ = try await bounded.close()
  }

  @Test("replacement and memory pressure evict deterministically")
  func replacementAndPressure() async throws {
    let executor = try MetalVolumeExecutor()
    let resourceLedger = try ledger(5)
    let residency = await executor.makeVolumeResidency(
      identity: try residencyIdentity(5),
      ledger: resourceLedger
    )
    let first = try await residency.publish(volume(5))
    let second = try await residency.publish(
      volume(6),
      replacementPolicy: .replaceExisting
    )
    #expect(first != second)
    let replaced = await residency.snapshot()
    #expect(replaced.residentVolumeCount == 1)
    #expect(replaced.lifetimePublicationCount == 2)
    #expect(replaced.lifetimeEvictionCount == 1)
    #expect((await resourceLedger.snapshot()).activeReservationCount == 1)
    let pressure = try await residency.evictForMemoryPressure()
    #expect(pressure?.reason == .memoryPressure)
    let empty = await residency.snapshot()
    #expect(empty.state == .empty)
    #expect(empty.lifetimeEvictionCount == 2)
    let released = await resourceLedger.snapshot()
    #expect(released.residentBytes == 0)
    #expect(released.cumulativeReservedBytes == released.cumulativeReleasedBytes)
  }

  @MainActor
  @Test("physical Metal frames reuse one volume allocation and stale work allocates nothing")
  func physicalReuseAndStaleSuppression() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let source = try volume(7)
    let firstRequest = try request(volume: source, cameraOffset: 0)
    let sessionIdentity = try ExecutionSessionIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.execution-session.v1", 1)
    )
    let gate = LatestWinsExecutionGate(sessionIdentity: sessionIdentity)
    let surface = try RenderPresentationSurfaceIdentity(
      opaqueIdentity: opaque("voxelia.tests.pa04.surface.v1", 1)
    )
    let authority = try RenderPresentationAuthority(
      authorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: opaque("voxelia.tests.pa04.presentation-authority.v1", 1)
      ),
      surfaceIdentity: surface,
      sessionIdentity: sessionIdentity,
      capacity: 16
    )
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: surface,
      viewport: firstRequest.viewport,
      device: device
    )
    target.setActive(false)
    let executor = try MetalVolumeExecutor()
    let resourceLedger = try ledger(6)
    let residency = await executor.makeVolumeResidency(
      identity: try residencyIdentity(6),
      ledger: resourceLedger
    )
    let handle = try await residency.publish(source)

    let staleTicket = try await gate.submit(workloadIdentity: firstRequest.contentIdentity)
    let stale = try ScheduledRenderRequest(ticket: staleTicket, request: firstRequest)
    _ = try await gate.submit(workloadIdentity: firstRequest.contentIdentity)
    let staleDecision = try await executor.executeResidentPresentation(
      scheduled: stale,
      residentVolume: handle,
      residency: residency,
      executionGate: gate,
      presentationAuthority: authority,
      target: target,
      ledger: resourceLedger,
      reservationIdentity: reservation(80)
    )
    guard case .executionSuppressed(.superseded) = staleDecision else {
      Issue.record("The stale generation was not suppressed before residency use")
      return
    }
    #expect((await residency.snapshot()).lifetimeReuseCount == 0)
    #expect((await authority.snapshot()).recordedTotal == 0)

    for index in 0..<3 {
      let frame = try request(
        volume: source,
        cameraOffset: Double(index) * 0.125,
        transferOffset: Double(index) * 0.1
      )
      let ticket = try await gate.submit(workloadIdentity: frame.contentIdentity)
      let scheduled = try ScheduledRenderRequest(ticket: ticket, request: frame)
      await #expect(throws: MetalContractError.presentationTargetInactive) {
        try await executor.executeResidentPresentation(
          scheduled: scheduled,
          residentVolume: handle,
          residency: residency,
          executionGate: gate,
          presentationAuthority: authority,
          target: target,
          ledger: resourceLedger,
          reservationIdentity: reservation(UInt8(81 + index))
        )
      }
    }

    let reused = await residency.snapshot()
    let active = await resourceLedger.snapshot()
    #expect(reused.lifetimePublicationCount == 1)
    #expect(reused.lifetimeReuseCount == 3)
    #expect(reused.residentVolumeCount == 1)
    #expect(reused.activeUseCount == 0)
    #expect(active.activeReservationCount == 1)
    #expect(active.lifetimeReservationCount == 4)
    #expect(active.residentBytes == reused.accountedResidentBytes)
    #expect(active.highWaterBytes > reused.accountedResidentBytes)
    #expect((await authority.snapshot()).recordedTotal == 0)

    _ = try await residency.clear(handle)
    let released = await resourceLedger.snapshot()
    #expect(released.activeReservationCount == 0)
    #expect(released.residentBytes == 0)
    #expect(released.cumulativeReservedBytes == released.cumulativeReleasedBytes)
  }
}
