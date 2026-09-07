// SPDX-License-Identifier: MIT

import Foundation
import Testing
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaCPU
import VoxeliaExecution
import VoxeliaGeometry
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

/// Resident block-range skipping successor: the resident march steps over
/// eight-voxel blocks whose haloed scalar range cannot classify to any
/// opacity. The ranges are a session-owned, ledger-reserved resource outside
/// the resident footprint and the preflight, and the output is byte-identical
/// to the unskipped march. Every value below is generated independently.
@Suite("Resident block-range skipping", .serialized)
struct ResidentBlockRangeSkippingTests {
  // MARK: - Spans

  @Test("transparent spans mirror the kernel's classify")
  func zeroOpacitySpans() throws {
    let none = try Self.spans([(0, 0.5), (255, 0.9)])
    #expect(none.below == -.infinity)
    #expect(none.above == .infinity)

    let leading = try Self.spans([(0, 0), (40, 0), (100, 0.12), (255, 0.6)])
    #expect(leading.below == 40)
    #expect(leading.above == .infinity)

    let trailing = try Self.spans([(0, 0.3), (100, 0.6), (220, 0), (255, 0)])
    #expect(trailing.below == -.infinity)
    #expect(trailing.above == 220)

    let both = try Self.transfer([(0, 0), (40, 0), (100, 0.12), (180, 0.6), (220, 0), (255, 0)])
    let bothSpans = MetalVolumeExecutor.zeroOpacitySpans(of: both)
    #expect(bothSpans.below == 40)
    #expect(bothSpans.above == 220)

    let transparent = try Self.spans([(0, 0), (40, 0), (255, 0)])
    #expect(transparent.below == .infinity)
    #expect(transparent.above == -.infinity)

    // A scalar equal to the first positive knot is not inside the leading
    // span; everything at or below the span bound classifies to zero.
    #expect(Float(100) > bothSpans.below)
    #expect(try both.classify(100).opacity == 0.12)
    #expect(try both.classify(40).opacity == 0)
    #expect(try both.classify(39.999).opacity == 0)
    #expect(try both.classify(-5).opacity == 0)
    #expect(try both.classify(40.001).opacity > 0)
    #expect(try both.classify(220).opacity == 0)
    #expect(try both.classify(219.999).opacity > 0)
    #expect(try both.classify(240).opacity == 0)
    #expect(try both.classify(300).opacity == 0)
  }

  // MARK: - Ownership and accounting

  @MainActor
  @Test("the ranges are session-owned and ledger-reserved outside the resident footprint and the preflight")
  func layoutAndLedgerAccounting() async throws {
    let dimensions = try VolumeDimensions(x: 20, y: 12, z: 9)
    let layout = try MetalResidentBlockRanges.layout(dimensions: dimensions)
    #expect(layout.blockCountX == 3)
    #expect(layout.blockCountY == 2)
    #expect(layout.blockCountZ == 2)
    #expect(layout.blockCount == 12)
    #expect(layout.byteCount == 96)
    #expect(throws: MetalContractError.residentBlockRangeLayoutOverflow) {
      try MetalResidentBlockRanges.layout(dimensions: VolumeDimensions(x: Int.max, y: 1, z: 1))
    }
    #expect(throws: MetalContractError.residentBlockRangeLayoutOverflow) {
      try MetalResidentBlockRanges.layout(
        dimensions: VolumeDimensions(x: 1 << 34, y: 1 << 20, z: 8)
      )
    }
    #expect(
      MetalRefusalRegistry.identity(for: .residentBlockRangeLayoutOverflow).code == "VOX-MTL-040"
    )

    let (session, _) = try await makeSession(byte: 11, targetActive: true)
    let volume = try Self.sessionVolume(dimensions: dimensions, seed: 0x1234_0001)
    let scene = try Self.scene(volume: volume, transfer: Self.transfer(Self.spanningMaterial))
    let preflight = try await session.preflightInitialResidentPresentation(
      scene: scene, mode: .settled
    )
    _ = try await session.publish(volume)
    let published = await session.snapshot()
    // Publication reserves the resident samples only: the ranges are neither
    // in the residency snapshot nor in the preflight footprints.
    #expect(published.residency.requestedResidentBytes == preflight.residentVolume.requestedBytes)
    #expect(published.residency.accountedResidentBytes == preflight.residentVolume.accountedBytes)
    #expect(published.residency.livePhysicalAllocationCount == 1)
    #expect(published.residency.lifetimePhysicalAllocationCount == 1)
    #expect(published.resources.activeReservationCount == 1)
    #expect(published.resources.residentBytes == published.residency.accountedResidentBytes)
    #expect(!session.residentBlockRanges.isAllocated)
    #expect(session.residentBlockRanges.accountedBytes == 0)

    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: Self.opaque("voxelia.tests.rbs.interaction.v1", 11)
    )
    _ = try session.beginInteraction(interaction)
    let first = try await session.submit(scene: scene, mode: .interactive)
    guard case .presented(let firstFrame) = first else {
      Issue.record("The first resident frame was suppressed")
      return
    }
    let presented = await session.snapshot()
    #expect(presented.residency.requestedResidentBytes == published.residency.requestedResidentBytes)
    #expect(presented.residency.accountedResidentBytes == published.residency.accountedResidentBytes)
    #expect(presented.residency.livePhysicalAllocationCount == 1)
    #expect(presented.residency.lifetimePhysicalAllocationCount == 1)
    #expect(presented.residency.lifetimePhysicalReleaseCount == 0)
    #expect(presented.resources.activeReservationCount == 2)
    let growth = presented.resources.residentBytes - published.resources.residentBytes
    #expect(growth > 0)
    #expect(firstFrame.presentation.blockRangeBytes == growth)
    #expect(session.residentBlockRanges.accountedBytes == growth)
    #expect(session.residentBlockRanges.isAllocated)
    #expect(session.residentBlockRanges.preparedLayout == layout)
    #expect(session.residentBlockRanges.preparedVolumeIdentity == volume.contentIdentity)
    #expect(firstFrame.presentation.emptySpaceSkipping)
    #expect(firstFrame.presentation.transientPhysicalAllocationCount == 4)
    #expect(firstFrame.presentation.transientRequestedResourceBytes == preflight.transientFrame.requestedBytes)
    #expect(firstFrame.presentation.transientAccountedResourceBytes == preflight.transientFrame.accountedBytes)
    // Planned admission, never a marched count: 16 x 16 rays, 18 samples each.
    #expect(firstFrame.presentation.result.accountedSamples == 256 * 18)

    // A second frame of the same volume reuses the prepared set.
    let second = try await session.submit(
      scene: Self.scene(volume: volume, transfer: Self.transfer(Self.spanningMaterial), cameraOffset: 0.25),
      mode: .interactive
    )
    guard case .presented(let secondFrame) = second else {
      Issue.record("The second resident frame was suppressed")
      return
    }
    let reused = await session.snapshot()
    #expect(reused.resources.residentBytes == presented.resources.residentBytes)
    #expect(reused.resources.activeReservationCount == 2)
    #expect(secondFrame.presentation.blockRangeBytes == growth)
    _ = try session.concludeInteraction(interaction)

    let closed = try await session.closeAndDrain()
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes)
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.residency.lifetimePhysicalAllocationCount == 1)
    #expect(!session.residentBlockRanges.isAllocated)
    #expect(session.residentBlockRanges.accountedBytes == 0)
  }

  @MainActor
  @Test("the ranges follow the resident volume through replacement and eviction")
  func rangesFollowTheResidentVolume() async throws {
    let dimensions = try VolumeDimensions(x: 20, y: 12, z: 9)
    let (session, _) = try await makeSession(byte: 12, targetActive: true)
    let volumeA = try Self.sessionVolume(dimensions: dimensions, seed: 0x2222_0001)
    let volumeB = try Self.sessionVolume(dimensions: dimensions, seed: 0x3333_0002)
    let material = try Self.transfer(Self.spanningMaterial)
    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: Self.opaque("voxelia.tests.rbs.interaction.v1", 12)
    )

    _ = try await session.publish(volumeA)
    _ = try session.beginInteraction(interaction)
    guard case .presented = try await session.submit(
      scene: Self.scene(volume: volumeA, transfer: material), mode: .interactive
    ) else {
      Issue.record("The frame of volume A was suppressed")
      return
    }
    let rangesA = try #require(session.residentBlockRanges.copiedRanges())
    #expect(session.residentBlockRanges.preparedVolumeIdentity == volumeA.contentIdentity)
    let withA = await session.snapshot()
    #expect(withA.resources.activeReservationCount == 2)
    let rangeBytes = session.residentBlockRanges.accountedBytes
    #expect(rangeBytes > 0)

    // Replacement: the previous reservation goes with the evicted volume.
    _ = try await session.publish(volumeB, replacementPolicy: .replaceExisting)
    #expect(!session.residentBlockRanges.isAllocated)
    #expect(session.residentBlockRanges.preparedVolumeIdentity == nil)
    let replaced = await session.snapshot()
    #expect(replaced.resources.activeReservationCount == 1)
    #expect(replaced.resources.residentBytes == replaced.residency.accountedResidentBytes)

    guard case .presented(let frameB) = try await session.submit(
      scene: Self.scene(volume: volumeB, transfer: material, cameraOffset: 0.5), mode: .interactive
    ) else {
      Issue.record("The frame of volume B was suppressed")
      return
    }
    let rangesB = try #require(session.residentBlockRanges.copiedRanges())
    #expect(session.residentBlockRanges.preparedVolumeIdentity == volumeB.contentIdentity)
    #expect(rangesB.count == rangesA.count)
    #expect(rangesB != rangesA)
    #expect(frameB.presentation.blockRangeBytes == rangeBytes)
    let withB = await session.snapshot()
    #expect(withB.resources.activeReservationCount == 2)
    #expect(withB.resources.residentBytes == withB.residency.accountedResidentBytes + rangeBytes)
    #expect(withB.residency.livePhysicalAllocationCount == 1)
    #expect(withB.residency.lifetimePhysicalAllocationCount == 2)
    #expect(withB.residency.lifetimePhysicalReleaseCount == 1)

    // Eviction without a replacement releases the ranges.
    let cleared = try await session.clearResidentVolume()
    #expect(cleared.reason == .explicitClear)
    #expect(!session.residentBlockRanges.isAllocated)
    let afterClear = await session.snapshot()
    #expect(afterClear.resources.activeReservationCount == 0)
    #expect(afterClear.resources.residentBytes == 0)

    _ = try await session.publish(volumeA)
    guard case .presented = try await session.submit(
      scene: Self.scene(volume: volumeA, transfer: material, cameraOffset: 0.75), mode: .interactive
    ) else {
      Issue.record("The frame of the republished volume was suppressed")
      return
    }
    #expect(session.residentBlockRanges.copiedRanges() == rangesA)
    let pressure = try await session.handleMemoryPressure()
    #expect(pressure?.reason == .memoryPressure)
    #expect(!session.residentBlockRanges.isAllocated)
    let afterPressure = await session.snapshot()
    #expect(afterPressure.resources.activeReservationCount == 0)
    #expect(afterPressure.resources.residentBytes == 0)
    _ = try session.concludeInteraction(interaction)

    let closed = try await session.closeAndDrain()
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes)
  }

  // MARK: - Range computation

  @Test("block ranges match an independent haloed computation and leave the resident samples untouched")
  func blockRangesMatchNaiveComputation() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let dimensions = try VolumeDimensions(x: 20, y: 12, z: 9)
    var values = [UInt8](repeating: 0, count: dimensions.voxelCount)
    var state: UInt32 = 0x0F1E_2D3C
    for z in 0..<dimensions.z {
      for y in 0..<dimensions.y {
        for x in 0..<dimensions.x {
          state = state &* 1_664_525 &+ 1_013_904_223
          // The haloed footprints of blocks (0, 0, 0) and (0, 0, 1) lie in
          // x, y < 9: written to the excluded stored band so those blocks
          // hold no included voxel; their neighbours are partially excluded.
          let excluded = x < 9 && y < 9
          values[x + y * dimensions.x + z * dimensions.x * dimensions.y] = excluded
            ? 250 + UInt8(truncatingIfNeeded: state >> 24) % 6
            : UInt8(truncatingIfNeeded: state >> 24) % 250
        }
      }
    }
    let exclusion = try ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
    let volume = try PH03Fixture.volume(
      dimensions: dimensions, values: values, storedValueExclusion: exclusion
    )
    let ledger = try Self.ledger(21)
    let executor = try MetalVolumeExecutor()
    let residency = await executor.makeVolumeResidency(
      identity: try Self.residencyIdentity(21), ledger: ledger
    )
    let handle = try await residency.publish(volume)
    let token = try await residency.acquire(
      handle,
      expectedVolumeIdentity: volume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity
    )
    let ranges = MetalResidentBlockRanges(reservationIdentity: try Self.reservation(21))
    let layout = try MetalResidentBlockRanges.layout(dimensions: dimensions)
    // The lease is scoped so the residency sees it returned before eviction.
    do {
    let lease = try await residency.borrow(token)
    let before = try unsafe Self.copiedSamples(lease, count: dimensions.voxelCount)
    let published = await ledger.snapshot()
    // A lease shorter than the volume is refused before any reservation.
    await #expect(throws: MetalContractError.residentVolumeAccountingMismatch) {
      try await ranges.prepare(
        lease: lease,
        volumeIdentity: volume.contentIdentity,
        dimensions: VolumeDimensions(x: 20, y: 12, z: 10),
        device: device,
        ledger: ledger
      )
    }
    #expect(!ranges.isAllocated)
    #expect((await ledger.snapshot()).activeReservationCount == published.activeReservationCount)

    let prepared = try await ranges.prepare(
      lease: lease,
      volumeIdentity: volume.contentIdentity,
      dimensions: dimensions,
      device: device,
      ledger: ledger
    )
    #expect(prepared.layout == layout)
    #expect(prepared.buffer.length == layout.byteCount)
    let observed = try #require(ranges.copiedRanges())
    #expect(observed.count == layout.blockCount)

    // Independent computation over the calibrated floats: identity
    // calibration, the excluded band ignored, one-voxel halo clamped.
    var excludedBlocks = 0
    for blockZ in 0..<layout.blockCountZ {
      for blockY in 0..<layout.blockCountY {
        for blockX in 0..<layout.blockCountX {
          var minimum = Float.greatestFiniteMagnitude
          var maximum = -Float.greatestFiniteMagnitude
          var included = false
          for z in max(0, blockZ * 8 - 1)..<min(dimensions.z, blockZ * 8 + 9) {
            for y in max(0, blockY * 8 - 1)..<min(dimensions.y, blockY * 8 + 9) {
              for x in max(0, blockX * 8 - 1)..<min(dimensions.x, blockX * 8 + 9) {
                guard let calibrated = try volume.calibratedIncludedValue(x: x, y: y, z: z) else {
                  continue
                }
                included = true
                minimum = min(minimum, Float(calibrated))
                maximum = max(maximum, Float(calibrated))
              }
            }
          }
          let range = observed[(blockZ * layout.blockCountY + blockY) * layout.blockCountX + blockX]
          if included {
            let margin = max(abs(minimum), abs(maximum)) * MetalResidentBlockRanges.rangeGuard
            #expect(range.x <= minimum && minimum - range.x <= margin * 1.001)
            #expect(range.y >= maximum && range.y - maximum <= margin * 1.001)
            #expect(range.x <= range.y)
          } else {
            excludedBlocks += 1
            #expect(range == MetalResidentBlockRanges.excludedRange)
            #expect(range.x > range.y)
          }
        }
      }
    }
    #expect(excludedBlocks == 2)
    #expect(observed[0] == MetalResidentBlockRanges.excludedRange)
    #expect(observed[layout.blockCountX * layout.blockCountY] == MetalResidentBlockRanges.excludedRange)

    // The resident sample buffer is untouched and the ranges are reserved
    // beside, not inside, the resident permit.
    let after = try unsafe Self.copiedSamples(lease, count: dimensions.voxelCount)
    #expect(after.map(\.bitPattern) == before.map(\.bitPattern))
    let reserved = await ledger.snapshot()
    #expect(reserved.activeReservationCount == published.activeReservationCount + 1)
    #expect(reserved.residentBytes == published.residentBytes + ranges.accountedBytes)
    #expect((await residency.snapshot()).livePhysicalAllocationCount == 1)
    #expect((await residency.snapshot()).accountedResidentBytes == published.residentBytes)

    // The same volume reuses the buffer; another identity recomputes.
    let again = try await ranges.prepare(
      lease: lease,
      volumeIdentity: volume.contentIdentity,
      dimensions: dimensions,
      device: device,
      ledger: ledger
    )
    #expect(again.buffer === prepared.buffer)
    #expect((await ledger.snapshot()) == reserved)
    let other = try await ranges.prepare(
      lease: lease,
      volumeIdentity: handle.residencyIdentity.digest,
      dimensions: dimensions,
      device: device,
      ledger: ledger
    )
    #expect(other.buffer !== prepared.buffer)
    #expect(ranges.preparedVolumeIdentity == handle.residencyIdentity.digest)
    #expect((await ledger.snapshot()).activeReservationCount == reserved.activeReservationCount)

    try await ranges.release(ledger: ledger)
    #expect(!ranges.isAllocated)
    #expect(ranges.accountedBytes == 0)
    }
    try await residency.release(token)
    _ = try await residency.clear(handle)
    let drained = await ledger.snapshot()
    #expect(drained.activeReservationCount == 0)
    #expect(drained.residentBytes == 0)
    #expect(drained.cumulativeReservedBytes == drained.cumulativeReleasedBytes)
  }

  // MARK: - Kernel witness

  @Test("the staged kernel's skipped march is lane-wise bit-identical to the unskipped march")
  func kernelSkippingIsByteIdentical() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let fixture = try Fixture.make()
    let ledger = try Self.ledger(31)
    let executor = try MetalVolumeExecutor()
    let residency = await executor.makeVolumeResidency(
      identity: try Self.residencyIdentity(31), ledger: ledger
    )
    let handle = try await residency.publish(fixture.volume)
    let token = try await residency.acquire(
      handle,
      expectedVolumeIdentity: fixture.volume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID,
      expectedLedgerIdentity: ledger.ledgerIdentity
    )
    let ranges = MetalResidentBlockRanges(reservationIdentity: try Self.reservation(31))
    // The lease is scoped so the residency sees it returned before eviction.
    do {
    let lease = try await residency.borrow(token)
    let prepared = try await ranges.prepare(
      lease: lease,
      volumeIdentity: fixture.volume.contentIdentity,
      dimensions: fixture.volume.layout.dimensions,
      device: device,
      ledger: ledger
    )
    let blockRanges = try #require(ranges.copiedRanges())
    let skippable = blockRanges.filter { $0.x > $0.y || $0.y <= 40 || $0.x >= 220 }.count
    #expect(blockRanges.filter { $0.x > $0.y }.count == 4, "fully excluded blocks")
    #expect(blockRanges.filter { $0.x >= 220 && $0.x <= $0.y }.count == 1, "trailing-span block")
    #expect(blockRanges.filter { $0.y <= 40 && $0.x <= $0.y }.count >= 4, "leading-span blocks")
    #expect(skippable < blockRanges.count, "opaque blocks remain")
    let harness = try KernelHarness(device: device)
    let blind = try harness.makeBuffer(
      [SIMD2<Float>](repeating: MetalResidentBlockRanges.excludedRange, count: blockRanges.count)
    )

    for lit in [false, true] {
      for camera in [try Fixture.axisAlignedCamera(), try Fixture.tiltedCamera()] {
        let request = try fixture.presentationRequest(camera: camera, lit: lit)
        let unskipped = try await executor.prepareResident(request)
        let skipped = try await executor.prepareResident(request, blockRanges: ranges)
        #expect(unskipped.counts[2].w == 0)
        #expect(unskipped.vectors[0].w == 0)
        #expect(unskipped.vectors[4].w == 0)
        #expect(skipped.counts[2].w == 8)
        #expect(skipped.vectors[0].w == 40)
        #expect(skipped.vectors[4].w == 220)
        #expect(skipped.counts[1].z == 200)
        #expect(skipped.controlRows == unskipped.controlRows)
        #expect(skipped.counts[0] == unskipped.counts[0])
        #expect(skipped.counts[1] == unskipped.counts[1])
        #expect(MetalVolumeExecutor.emptySpaceSkipping(skipped))
        #expect(!MetalVolumeExecutor.emptySpaceSkipping(unskipped))

        let reference = try unsafe harness.march(
          samples: lease.buffer.buffer, prepared: unskipped, ranges: nil
        )
        let witness = try unsafe harness.march(
          samples: lease.buffer.buffer, prepared: skipped, ranges: prepared.buffer
        )
        #expect(reference.count == witness.count)
        var differingLanes = 0
        for index in reference.indices {
          for lane in 0..<4 where reference[index][lane].bitPattern != witness[index][lane].bitPattern {
            differingLanes += 1
          }
        }
        #expect(differingLanes == 0, "lit \(lit): \(differingLanes) lanes differ")
        let opaquePixels = reference.filter { $0.w > 0.5 }.count
        #expect(opaquePixels > 20, "lit \(lit): the field renders \(opaquePixels) opaque pixels")

        // Liveness: a range set that marks every block excluded steps over
        // the whole interior, so the skip path is exercised, not bypassed.
        // Only the half-voxel border band, which is never skipped, remains.
        let stepped = try unsafe harness.march(
          samples: lease.buffer.buffer, prepared: skipped, ranges: blind
        )
        let referenceOpacity = reference.reduce(Float(0)) { $0 + $1.w }
        let steppedOpacity = stepped.reduce(Float(0)) { $0 + $1.w }
        #expect(steppedOpacity < referenceOpacity * 0.25, "lit \(lit): \(steppedOpacity) vs \(referenceOpacity)")
        #expect(stepped != reference)
      }
    }
    try await ranges.release(ledger: ledger)
    }
    try await residency.release(token)
    _ = try await residency.clear(handle)
    let drained = await ledger.snapshot()
    #expect(drained.residentBytes == 0)
    #expect(drained.cumulativeReservedBytes == drained.cumulativeReleasedBytes)
  }

  @Test("scaled and adjacent reverse rays preserve thin block-boundary structure bit for bit")
  func scaledAdjacentRaysPreserveThinStructure() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let harness = try KernelHarness(device: device)
    let executor = try MetalVolumeExecutor()
    // Every dimension ends in a partial block. The one-voxel sheet lies at
    // x = 16, exactly on a block boundary and inside its neighbour's halo.
    let dimensions = try VolumeDimensions(x: 33, y: 25, z: 19)
    var values = [UInt8](repeating: 0, count: dimensions.voxelCount)
    for z in 3...15 {
      for y in 4...20 {
        values[16 + y * dimensions.x + z * dimensions.x * dimensions.y] = 160
      }
    }
    for (caseIndex, scale) in [1.0, 1_000_000.0].enumerated() {
      let volume = try PH03Fixture.volume(
        dimensions: dimensions,
        values: values,
        spacing: VoxelSpacing3D(x: scale, y: scale, z: scale)
      )
      let byte = UInt8(71 + caseIndex)
      let ledger = try Self.ledger(byte)
      let residency = await executor.makeVolumeResidency(
        identity: try Self.residencyIdentity(byte), ledger: ledger
      )
      let handle = try await residency.publish(volume)
      let token = try await residency.acquire(
        handle,
        expectedVolumeIdentity: volume.contentIdentity,
        expectedDeviceRegistryID: executor.deviceRegistryID,
        expectedLedgerIdentity: ledger.ledgerIdentity
      )
      let ranges = MetalResidentBlockRanges(reservationIdentity: try Self.reservation(byte))
      do {
        let lease = try await residency.borrow(token)
        let preparedRanges = try await ranges.prepare(
          lease: lease,
          volumeIdentity: volume.contentIdentity,
          dimensions: dimensions,
          device: device,
          ledger: ledger
        )
        let copiedRanges = try #require(ranges.copiedRanges())
        #expect(copiedRanges.contains { $0.y <= 40 })
        #expect(copiedRanges.contains { $0.y > 40 })
        let blind = try harness.makeBuffer(
          [SIMD2<Float>](repeating: MetalResidentBlockRanges.excludedRange, count: copiedRanges.count)
        )
        // Adjacent spin poses, mixed-sign traversal and the reverse view.
        // Scaling all lengths preserves rays in voxel space. At the large
        // scale every nonzero indexDirection is below the old 1e-6 cutoff,
        // which skipped the sheet after entering the first empty block.
        for angle in [0.45, 0.453, Double.pi - 0.45, Double.pi + 0.45] {
          for (step, depth) in [(0.3, 41.17), (0.9, 41.17), (0.3, 20.87), (0.9, 20.87)] {
            let request = try Self.thinSheetRequest(
              volume: volume, scale: scale, angle: angle, step: step, depth: depth
            )
            let ordinary = try await executor.prepareResident(request)
            let accelerated = try await executor.prepareResident(request, blockRanges: ranges)
            let reference = try unsafe harness.march(
              samples: lease.buffer.buffer, prepared: ordinary, ranges: nil
            )
            let witness = try unsafe harness.march(
              samples: lease.buffer.buffer, prepared: accelerated, ranges: preparedRanges.buffer
            )
            let differingLanes = zip(reference, witness).reduce(0) { count, pair in
              count + (0..<4).filter {
                pair.0[$0].bitPattern != pair.1[$0].bitPattern
              }.count
            }
            #expect(
              differingLanes == 0,
              "scale \(scale), angle \(angle), step \(step), depth \(depth): \(differingLanes) lanes differ"
            )
            #expect(reference.filter { $0.w > 0.1 }.count > 20, "the thin sheet must remain visible")
            let suppressed = try unsafe harness.march(
              samples: lease.buffer.buffer, prepared: accelerated, ranges: blind
            )
            #expect(suppressed.allSatisfy { $0.w == 0 }, "the witness must exercise block skipping")
          }
        }
        try await ranges.release(ledger: ledger)
      }
      try await residency.release(token)
      _ = try await residency.clear(handle)
      let drained = await ledger.snapshot()
      #expect(drained.residentBytes == 0)
      #expect(drained.cumulativeReservedBytes == drained.cumulativeReleasedBytes)
    }
  }

  private static func thinSheetRequest(
    volume: NativeScalarVolume,
    scale: Double,
    angle: Double,
    step: Double,
    depth unscaledDepth: Double
  ) throws -> RenderRequest {
    let view = (x: cos(angle), y: sin(angle))
    let column = (x: -view.y, y: view.x)
    // Both depths end with a shortened sample; the shorter one ends inside
    // the contributing sheet so dropping that terminal sample is observable.
    let depth = unscaledDepth * scale
    let camera = try ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(
        x: (16 - view.x * 20.585 - column.x * 6.6) * scale,
        y: (12 - view.y * 20.585 - column.y * 6.6) * scale,
        z: 2.4 * scale
      ),
      columnDirection: UnitVector3D(x: column.x, y: column.y, z: 0),
      rowDirection: UnitVector3D(x: 0, y: 0, z: 1),
      viewDirection: UnitVector3D(x: view.x, y: view.y, z: 0),
      columnSpacing: 1.2 * scale,
      rowSpacing: 1.2 * scale,
      depth: depth
    )
    let viewport = try RenderViewport(columns: 12, rows: 12)
    let sampleCount = UInt64((depth / (step * scale)).rounded(.up))
    return try RenderRequest(
      scene: RenderScene(
        volume: volume,
        camera: camera,
        transferFunction: Self.transfer(Self.spanningMaterial),
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      ),
      viewport: viewport,
      quality: RenderQualityCommitment(
        sampleStepLength: step * scale,
        referenceSampleLength: scale,
        maximumPixelCount: UInt64(viewport.pixelCount),
        maximumSamplesPerRay: sampleCount,
        maximumTotalSamples: UInt64(viewport.pixelCount) * sampleCount
      ),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
  }

  @Test("the packing change leaves the unskipped transient path on the CPU reference")
  func residentPresentationMatchesReference() async throws {
    let fixture = try Fixture.make()
    let camera = try Fixture.axisAlignedCamera(depth: 24)
    let viewport = try RenderViewport(columns: 24, rows: 24)
    let request = try RenderRequest(
      scene: RenderScene(
        volume: fixture.volume,
        camera: camera,
        transferFunction: fixture.renderTransfer,
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      ),
      viewport: viewport,
      quality: RenderQualityCommitment(
        sampleStepLength: 1,
        referenceSampleLength: 1,
        maximumPixelCount: UInt64(viewport.pixelCount),
        maximumSamplesPerRay: 24,
        maximumTotalSamples: UInt64(viewport.pixelCount * 24)
      ),
      outputProfile: .linearPremultipliedRGBA64,
      outputIntent: .offscreenReadback
    )
    var rays = [FiniteRaySegment3D]()
    for row in 0..<viewport.rows {
      for column in 0..<viewport.columns {
        rays.append(try camera.ray(column: column, row: row, viewport: viewport))
      }
    }
    let reference = try ReferenceVolumeRenderer.render(
      volume: fixture.volume,
      rays: ParallelRayBundle(rays: rays),
      columns: viewport.columns,
      rows: viewport.rows,
      transferFunction: fixture.referenceTransfer,
      plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
    )
    let ledger = try Self.ledger(41)
    let observation = try await MetalVolumeExecutor().execute(
      request: request, ledger: ledger, reservationIdentity: Self.reservation(41)
    )
    let observed = try Self.components(from: observation.result)
    let expected = reference.pixels.flatMap { [$0.red, $0.green, $0.blue, $0.opacity] }
    #expect(observed.count == expected.count)
    let maximumError = zip(observed, expected).map { abs($0 - $1) }.max() ?? .infinity
    #expect(maximumError <= 0.000_01, "maximum component error: \(maximumError)")
    let opaquePixels = reference.pixels.filter { $0.opacity > 0.5 }.count
    #expect(opaquePixels > 20, "the field renders \(opaquePixels) opaque pixels")
    #expect(observation.result.accountedSamples == request.maximumAdmittedSamples)
    let drained = await ledger.snapshot()
    #expect(drained.activeReservationCount == 0)
    #expect(drained.residentBytes == 0)
  }

  @MainActor
  @Test("ranges the ledger budget cannot admit leave the frame unskipped and disclosed, never refused")
  func budgetBoundedRanges() async throws {
    let dimensions = try VolumeDimensions(x: 20, y: 12, z: 9)
    let volume = try Self.sessionVolume(dimensions: dimensions, seed: 0x6666_0006)
    let material = try Self.transfer(Self.spanningMaterial)
    // Measure the preflighted peak, then budget a session to exactly that.
    let (wide, _) = try await makeSession(byte: 61, targetActive: true)
    let workload = try await wide.preflightInitialResidentPresentation(
      scene: Self.scene(volume: volume, transfer: material), mode: .settled
    )
    _ = try await wide.closeAndDrain()
    let (exact, _) = try await makeSession(
      byte: 62, targetActive: true, maximumResidentBytes: workload.combinedPeakAccountedBytes
    )
    _ = try await exact.publish(volume)
    let interaction = try RenderPolicyInteractionIdentity(
      opaqueIdentity: Self.opaque("voxelia.tests.rbs.interaction.v1", 62)
    )
    _ = try exact.beginInteraction(interaction)
    let decision = try await exact.submit(
      scene: Self.scene(volume: volume, transfer: material), mode: .interactive
    )
    guard case .presented(let frame) = decision else {
      Issue.record("The exactly budgeted frame was suppressed")
      return
    }
    #expect(!frame.presentation.emptySpaceSkipping)
    #expect(frame.presentation.blockRangeBytes == 0)
    #expect(!exact.residentBlockRanges.isAllocated)
    #expect(exact.residentBlockRanges.accountedBytes == 0)
    let after = await exact.snapshot()
    #expect(after.resources.highWaterBytes == workload.combinedPeakAccountedBytes)
    #expect(after.resources.residentBytes == workload.residentVolume.accountedBytes)
    #expect(after.resources.activeReservationCount == 1)
    _ = try exact.concludeInteraction(interaction)
    let closed = try await exact.closeAndDrain()
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes)
  }

  // MARK: - Disclosure

  @MainActor
  @Test("the observation discloses skipping for a material with a transparent span only")
  func observationDisclosesSkipping() async throws {
    let dimensions = try VolumeDimensions(x: 20, y: 12, z: 9)
    let volume = try Self.sessionVolume(dimensions: dimensions, seed: 0x4444_0004)
    for (byte, material, expected) in [
      (UInt8(51), Self.spanningMaterial, true),
      (UInt8(52), [(0.0, 0.3), (255.0, 0.9)], false),
    ] {
      let (session, _) = try await makeSession(byte: byte, targetActive: true)
      _ = try await session.publish(volume)
      let interaction = try RenderPolicyInteractionIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.interaction.v1", byte)
      )
      _ = try session.beginInteraction(interaction)
      let decision = try await session.submit(
        scene: Self.scene(volume: volume, transfer: Self.transfer(material)), mode: .interactive
      )
      guard case .presented(let frame) = decision else {
        Issue.record("The resident frame was suppressed")
        return
      }
      #expect(frame.presentation.emptySpaceSkipping == expected)
      #expect(frame.presentation.blockRangeBytes > 0)
      #expect(frame.presentation.blockRangeBytes == session.residentBlockRanges.accountedBytes)
      _ = try session.concludeInteraction(interaction)
      let closed = try await session.closeAndDrain()
      #expect(closed.resources.residentBytes == 0)
    }
  }

  // MARK: - Helpers

  private static let spanningMaterial: [(Double, Double)] = [
    (0, 0), (40, 0), (100, 0.12), (180, 0.6), (220, 0), (255, 0),
  ]

  private static func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private static func ledger(_ byte: UInt8) throws -> BoundedResourceLedger {
    BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: opaque("voxelia.tests.rbs.ledger.v1", byte)
      ),
      budget: try ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      )
    )
  }

  private static func residencyIdentity(_ byte: UInt8) throws -> MetalVolumeResidencyIdentity {
    try MetalVolumeResidencyIdentity(opaqueIdentity: opaque("voxelia.tests.rbs.residency.v1", byte))
  }

  private static func reservation(_ byte: UInt8) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(opaqueIdentity: opaque("voxelia.tests.rbs.reservation.v1", byte))
  }

  private static func transfer(_ points: [(Double, Double)]) throws -> RenderTransferFunction {
    try RenderTransferFunction(
      controlPoints: points.map { scalar, opacity in
        RenderTransferControlPoint(
          scalar: scalar,
          value: try RenderLinearRGBA(red: 0.8, green: 0.5, blue: 0.3, opacity: opacity)
        )
      }
    )
  }

  private static func spans(_ points: [(Double, Double)]) throws -> (below: Float, above: Float) {
    MetalVolumeExecutor.zeroOpacitySpans(of: try transfer(points))
  }

  private static func sessionVolume(
    dimensions: VolumeDimensions, seed: UInt32
  ) throws -> NativeScalarVolume {
    var state = seed
    var values = [UInt8]()
    values.reserveCapacity(dimensions.voxelCount)
    for _ in 0..<dimensions.voxelCount {
      state = state &* 1_664_525 &+ 1_013_904_223
      values.append(UInt8(truncatingIfNeeded: state >> 24))
    }
    return try PH03Fixture.volume(dimensions: dimensions, values: values)
  }

  private static func scene(
    volume: NativeScalarVolume,
    transfer: RenderTransferFunction,
    cameraOffset: Double = 0
  ) throws -> RenderScene {
    try RenderScene(
      volume: volume,
      camera: ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: cameraOffset, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1.25,
        rowSpacing: 0.75,
        depth: 9
      ),
      transferFunction: transfer,
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
  }

  private static func policy() throws -> RenderPolicyConfiguration {
    try RenderPolicyConfiguration(
      qualityRungs: [
        RenderQualityCommitment(
          sampleStepLength: 0.5,
          referenceSampleLength: 1,
          maximumPixelCount: 4_096,
          maximumSamplesPerRay: 64,
          maximumTotalSamples: 262_144,
          presentationReconstructionRadius: 0,
          presentationHistoryWeight: 0,
          presentationRayRaster: nil,
          presentationHistoryMotionScale: nil,
          retainsPresentationHistory: false
        ),
      ],
      interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
      promotionEvidenceCount: 2,
      initialRungIndex: 0,
      interactivePresentationEvidence: .scheduled
    )
  }

  @MainActor
  private func makeSession(
    byte: UInt8,
    targetActive: Bool,
    maximumResidentBytes: UInt64 = 16 * 1_024 * 1_024
  ) async throws -> (MetalRenderSession, MetalLayerPresentationTarget) {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    let target = try MetalLayerPresentationTarget(
      layer: CAMetalLayer(),
      surfaceIdentity: RenderPresentationSurfaceIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.surface.v1", byte)
      ),
      viewport: RenderViewport(columns: 16, rows: 16),
      device: device
    )
    target.setActive(targetActive)
    let session = try await MetalRenderSession(
      target: target,
      sessionIdentity: ExecutionSessionIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.session.v1", byte)
      ),
      residencyIdentity: MetalVolumeResidencyIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.session-residency.v1", byte)
      ),
      ledgerIdentity: ResourceLedgerIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.session-ledger.v1", byte)
      ),
      resourceBudget: ResourceBudget(
        maximumResidentBytes: maximumResidentBytes,
        allocationGranularityBytes: 16 * 1_024
      ),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.rbs.authority.v1", byte)
      ),
      policyConfiguration: Self.policy(),
      observationCapacity: 16
    )
    return (session, target)
  }

  @unsafe
  private static func copiedSamples(_ lease: MetalResidentVolumeLease, count: Int) throws -> [Float] {
    let pointer = unsafe lease.buffer.buffer.contents().bindMemory(to: Float.self, capacity: count)
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }

  private static func components(from result: RenderResult) throws -> [Double] {
    let readback: RenderReadback
    switch result.output {
    case .offscreenReadback(let value), .presentationAndReadback(let value):
      readback = value
    case .presentationCompleted:
      Issue.record("Metal execution must return its requested readback")
      return []
    }
    var components = [Double]()
    components.reserveCapacity(readback.storage.count / 8)
    for offset in stride(from: 0, to: readback.storage.count, by: 8) {
      var bits: UInt64 = 0
      for index in 0..<8 {
        bits |= UInt64(try readback.storage.byte(at: offset + index)) << UInt64(index * 8)
      }
      components.append(Double(bitPattern: bits))
    }
    return components
  }

  /// A 32x32x24 field with whole blocks of a fully transparent background,
  /// a bright sphere with a core above the trailing transparent span, a
  /// slab, a whole block above the trailing span and an excluded stored band
  /// that wholly covers four blocks. Values are generated by a linear
  /// congruential sequence.
  private struct Fixture {
    static let size = (x: 32, y: 32, z: 24)
    let volume: NativeScalarVolume
    let renderTransfer: RenderTransferFunction
    let referenceTransfer: ReferenceTransferFunction

    static func make() throws -> Fixture {
      let dimensions = try VolumeDimensions(x: size.x, y: size.y, z: size.z)
      var values = [UInt8](repeating: 0, count: dimensions.voxelCount)
      var state: UInt32 = 0x5A5A_1234
      func draw(_ modulus: UInt32) -> UInt8 {
        state = state &* 1_664_525 &+ 1_013_904_223
        return UInt8(truncatingIfNeeded: (state >> 24) % modulus)
      }
      for z in 0..<size.z {
        for y in 0..<size.y {
          for x in 0..<size.x {
            let dx = Double(x) - 16
            let dy = Double(y) - 10
            let dz = Double(z) - 12
            let distance = (dx * dx + dy * dy + dz * dz).squareRoot()
            let value: UInt8
            if y >= 22, z >= 7, z < 17 {
              value = 250 + draw(6)  // excluded stored band
            } else if x >= 23, y < 9, z >= 15 {
              value = 225 + draw(20)  // a whole block above the trailing span
            } else if distance <= 3 {
              value = 225 + draw(20)  // sphere core above the trailing span
            } else if distance <= 7 {
              value = 150 + draw(50)  // opaque sphere shell
            } else if y >= 16, y < 22, z >= 8 {
              value = 110 + draw(20)  // translucent slab
            } else {
              value = draw(39)  // transparent background, 0...38
            }
            values[x + y * size.x + z * size.x * size.y] = value
          }
        }
      }
      let volume = try PH03Fixture.volume(
        dimensions: dimensions,
        values: values,
        storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
      )
      let points: [(Double, Double, Double, Double, Double)] = [
        (0, 0, 0, 0, 0),
        (40, 0, 0, 0, 0),
        (100, 0.9, 0.7, 0.6, 0.12),
        (180, 0.9, 0.7, 0.6, 0.6),
        (220, 0.2, 0.4, 0.8, 0),
        (255, 0.2, 0.4, 0.8, 0),
      ]
      let renderTransfer = try RenderTransferFunction(
        controlPoints: points.map {
          RenderTransferControlPoint(
            scalar: $0.0,
            value: try RenderLinearRGBA(red: $0.1, green: $0.2, blue: $0.3, opacity: $0.4)
          )
        }
      )
      let referenceTransfer = try ReferenceTransferFunction(
        controlPoints: points.map {
          ReferenceTransferControlPoint(
            scalar: $0.0,
            value: try ReferenceRGBA(red: $0.1, green: $0.2, blue: $0.3, opacity: $0.4)
          )
        }
      )
      return Fixture(
        volume: volume, renderTransfer: renderTransfer, referenceTransfer: referenceTransfer
      )
    }

    static func axisAlignedCamera(depth: Double = 25) throws -> ParallelRenderCamera {
      try ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
        columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
        rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
        viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
        columnSpacing: 1.375,
        rowSpacing: 1.375,
        depth: depth
      )
    }

    /// A camera whose rays cross block boundaries on every axis.
    static func tiltedCamera() throws -> ParallelRenderCamera {
      let view = normalized((0.22, 0.14, 1))
      let column = normalized((view.2, 0, -view.0))
      let row = (
        view.1 * column.2 - view.2 * column.1,
        view.2 * column.0 - view.0 * column.2,
        view.0 * column.1 - view.1 * column.0
      )
      return try ParallelRenderCamera(
        nearPlaneOrigin: FinitePoint3D(x: -2, y: -2, z: -0.5),
        columnDirection: UnitVector3D(x: column.0, y: column.1, z: column.2),
        rowDirection: UnitVector3D(x: row.0, y: row.1, z: row.2),
        viewDirection: UnitVector3D(x: view.0, y: view.1, z: view.2),
        columnSpacing: 1.5,
        rowSpacing: 1.5,
        depth: 25
      )
    }

    private static func normalized(_ vector: (Double, Double, Double)) -> (Double, Double, Double) {
      let length = (vector.0 * vector.0 + vector.1 * vector.1 + vector.2 * vector.2).squareRoot()
      return (vector.0 / length, vector.1 / length, vector.2 / length)
    }

    func presentationRequest(camera: ParallelRenderCamera, lit: Bool) throws -> RenderRequest {
      let background = try RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      let scene: RenderScene = if lit {
        try RenderScene(
          volume: volume,
          camera: camera,
          transferFunction: renderTransfer,
          background: background,
          lighting: .physicalGradientHeadlight,
          headlightPolicy: RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1)
        )
      } else {
        try RenderScene(
          volume: volume,
          camera: camera,
          transferFunction: renderTransfer,
          background: background
        )
      }
      let viewport = try RenderViewport(columns: 24, rows: 24)
      return try RenderRequest(
        scene: scene,
        viewport: viewport,
        quality: RenderQualityCommitment(
          sampleStepLength: 0.125,
          referenceSampleLength: 1,
          maximumPixelCount: UInt64(viewport.pixelCount),
          maximumSamplesPerRay: 200,
          maximumTotalSamples: UInt64(viewport.pixelCount * 200)
        ),
        outputProfile: .displayPremultipliedRGBA8,
        outputIntent: .presentationOnly
      )
    }
  }

  /// Drives the staged raycast kernel with the executor's resident packing
  /// into a shared output raster so both marches can be compared bit for bit.
  private struct KernelHarness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLComputePipelineState

    init(device: any MTLDevice) throws {
      self.device = device
      let artifact = try MetalShaderAuthority.stagedArtifact()
      let data = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
      let library = try device.makeLibrary(data: data)
      guard let function = library.makeFunction(name: MetalShaderAuthority.requiredEntryPoint),
            let queue = device.makeCommandQueue()
      else {
        throw MetalContractError.shaderEntryPointMissing
      }
      pipeline = try device.makeComputePipelineState(function: function)
      self.queue = queue
    }

    @unsafe
    func march(
      samples: any MTLBuffer,
      prepared: MetalVolumeExecutor.PreparedResidentExecution,
      ranges: (any MTLBuffer)?
    ) throws -> [SIMD4<Float>] {
      let controlBuffer = try makeBuffer(prepared.controlRows)
      let vectorBuffer = try makeBuffer(prepared.vectors)
      let countBuffer = try makeBuffer(prepared.counts)
      let columns = Int(prepared.allocationShape.viewportColumns)
      let rows = Int(prepared.allocationShape.viewportRows)
      guard let outputBuffer = device.makeBuffer(
        length: prepared.allocationShape.outputByteCount, options: .storageModeShared
      ) else {
        throw MetalContractError.resourceAllocationFailed
      }
      guard let commandBuffer = queue.makeCommandBuffer(),
            let encoder = commandBuffer.makeComputeCommandEncoder()
      else {
        throw MetalContractError.commandEncodingFailed
      }
      encoder.setComputePipelineState(pipeline)
      encoder.setBuffer(samples, offset: 0, index: 0)
      encoder.setBuffer(controlBuffer, offset: 0, index: 1)
      encoder.setBuffer(vectorBuffer, offset: 0, index: 2)
      encoder.setBuffer(countBuffer, offset: 0, index: 3)
      encoder.setBuffer(outputBuffer, offset: 0, index: 4)
      encoder.setBuffer(ranges ?? countBuffer, offset: 0, index: 5)
      let width = max(1, min(pipeline.threadExecutionWidth, columns))
      let height = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / width, rows))
      encoder.dispatchThreads(
        MTLSize(width: columns, height: rows, depth: 1),
        threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1)
      )
      encoder.endEncoding()
      commandBuffer.commit()
      commandBuffer.waitUntilCompleted()
      guard commandBuffer.status == .completed else {
        throw MetalContractError.commandExecutionFailed
      }
      let count = columns * rows
      let pointer = unsafe outputBuffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
      return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    func makeBuffer<Element>(_ values: [Element]) throws -> any MTLBuffer {
      let byteCount = values.count * MemoryLayout<Element>.stride
      guard let buffer = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
        throw MetalContractError.resourceAllocationFailed
      }
      unsafe values.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe buffer.contents().copyMemory(from: base, byteCount: bytes.count)
      }
      return buffer
    }
  }
}
