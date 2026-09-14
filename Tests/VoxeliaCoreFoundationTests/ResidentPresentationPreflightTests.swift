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

@MainActor
@Suite("Existing resident-presentation preflight", .serialized)
struct ResidentPresentationPreflightTests {
  @Test("preflight preserves all counters and predicts the actual transient reservation")
  func exactFrameFootprint() async throws {
    let workload = try await withFixture { fixture in
      let scene = try scene(fixture.volume)
      let initial = try await fixture.session.preflightInitialResidentPresentation(scene: scene, mode: .settled)
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let before = await fixture.session.snapshot()
      for _ in 0..<20 {
        let result = try await fixture.session.preflightResidentPresentation(scene: scene, mode: .settled)
        #expect(result.requestIdentity == initial.requestIdentity)
        #expect(result.transientFrame == initial.transientFrame)
      }
      verifyUnchanged(await fixture.session.snapshot(), before)
      await #expect(throws: MetalContractError.presentationTargetInactive) {
        try await fixture.session.submit(scene: scene, mode: .settled)
      }
      let after = await fixture.session.snapshot()
      // Submission may add an optional resident cache. Subtract its retained
      // occupancy to compare the transient reservation, not the entire peak.
      #expect(after.resources.highWaterBytes - after.resources.residentBytes == initial.transientFrame.accountedBytes)
      #expect(after.resources.residentBytes >= initial.residentVolume.accountedBytes)
      return initial
    }
    try await withFixture(maximumBytes: workload.combinedPeakAccountedBytes) { fixture in
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let result = try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled)
      #expect(result.transientFrame == workload.transientFrame)
    }
    try await withFixture(maximumBytes: workload.combinedPeakAccountedBytes - 1) { fixture in
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let before = await fixture.session.snapshot()
      await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
        try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled)
      }
      verifyUnchanged(await fixture.session.snapshot(), before)
    }
  }

  @Test("mask bindings are exact, live and optional without acquiring uses")
  func maskAuthority() async throws {
    try await withFixture { fixture in
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let data = try maskData(fixture.volume, bits: 0x0F)
      let second = try maskData(fixture.volume, bits: 0xF0)
      let handle = try await fixture.context.publishMaskData(data)
      let other = try await fixture.context.publishMaskData(second)
      let masking = try RenderVolumeMasking(data: data, visibilityMaskIndex: 0, visibleOutsideMask: false,
        appearances: [], maximumAppearanceCount: 1)
      let request = try scene(fixture.volume, masking: masking)
      let before = await fixture.session.snapshot()
      _ = try await fixture.session.preflightResidentPresentation(scene: request, mode: .settled, residentMaskData: handle)
      verifyUnchanged(await fixture.session.snapshot(), before)
      await #expect(throws: MetalContractError.residentVolumeMissing) {
        try await fixture.session.preflightResidentPresentation(scene: request, mode: .settled)
      }
      await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
        try await fixture.session.preflightResidentPresentation(scene: request, mode: .settled, residentMaskData: other)
      }
      await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
        try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled,
          residentMaskData: handle)
      }
      verifyUnchanged(await fixture.session.snapshot(), before)
      let foreign = try await MetalRenderContext(residencyIdentity: .init(opaqueIdentity: opaque(50)),
        ledgerIdentity: .init(opaqueIdentity: opaque(51)),
        resourceBudget: .init(maximumResidentBytes: 1_048_576, allocationGranularityBytes: 16_384))
      do {
        let foreignHandle = try await foreign.publishMaskData(data)
        await #expect(throws: MetalContractError.residentVolumeForeignHandle) {
          try await fixture.session.preflightResidentPresentation(scene: request, mode: .settled,
            residentMaskData: foreignHandle)
        }
        _ = try await foreign.closeAndDrain()
      } catch { _ = try await foreign.closeAndDrain(); throw error }
      verifyUnchanged(await fixture.session.snapshot(), before)
      _ = try await fixture.context.clear(handle)
      let cleared = await fixture.session.snapshot()
      await #expect(throws: MetalContractError.residentVolumeEvicted) {
        try await fixture.session.preflightResidentPresentation(scene: request, mode: .settled, residentMaskData: handle)
      }
      verifyUnchanged(await fixture.session.snapshot(), cleared)
    }
  }

  @Test("missing, changed, cancelled and unrepresentable inputs never submit or reserve")
  func refusal() async throws {
    try await withFixture { fixture in
      let before = await fixture.session.snapshot()
      await #expect(throws: MetalContractError.residentVolumeMissing) {
        try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled)
      }
      verifyUnchanged(await fixture.session.snapshot(), before)
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let resident = await fixture.session.snapshot()
      let other = try PH03Fixture.volume(dimensions: (2, 2, 2), values: Array(repeating: 50, count: 8))
      await #expect(throws: MetalContractError.residentVolumeContentMismatch) {
        try await fixture.session.preflightResidentPresentation(scene: scene(other), mode: .settled)
      }
      let clipping = try RenderVolumeClipping(halfSpaces: [.init(point: .init(x: 1e100, y: 0, z: 0),
        normal: .init(x: 1, y: 0, z: 0), keepsPositive: true, boundaryTolerance: 0)])
      await #expect(throws: MetalContractError.deviceClippingNotRepresentable) {
        try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume, clipping: clipping),
          mode: .settled)
      }
      let task = Task { try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume),
        mode: .settled) }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      verifyUnchanged(await fixture.session.snapshot(), resident)
      _ = try await fixture.session.closeAndDrain()
      await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
        try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled)
      }
    }
  }

  @Test("resident gradient fields are validated against the requested lighting")
  func gradientAuthority() async throws {
    try await withFixture { fixture in
      let base = try scene(fixture.volume)
      let lit = try RenderScene(volume: base.volume, camera: base.camera, transferFunction: base.transferFunction,
        background: base.background, lighting: .physicalGradientHeadlight,
        headlightPolicy: .init(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
          gradientFieldFilter: .binomialSevenTap))
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
      let before = await fixture.session.snapshot()
      await #expect(throws: MetalContractError.residentGradientFieldMismatch) {
        try await fixture.session.preflightResidentPresentation(scene: lit, mode: .settled)
      }
      verifyUnchanged(await fixture.session.snapshot(), before)
      try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume,
        replacementPolicy: .replaceExisting, gradientFieldFilter: .binomialSevenTap))
      let filtered = await fixture.session.snapshot()
      _ = try await fixture.session.preflightResidentPresentation(scene: lit, mode: .settled)
      _ = try await fixture.session.preflightResidentPresentation(scene: base, mode: .settled)
      verifyUnchanged(await fixture.session.snapshot(), filtered)
    }
  }

  #if DEBUG
    @Test("target mutation or mask eviction after admission invalidates the captured request",
      arguments: [false, true])
    func lateMutation(_ evict: Bool) async throws {
      try await withFixture { fixture in
        try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
        let data = try maskData(fixture.volume, bits: 0x0F)
        let handle = try await fixture.context.publishMaskData(data)
        let masking = try RenderVolumeMasking(data: data, visibilityMaskIndex: 0, visibleOutsideMask: false,
          appearances: [], maximumAppearanceCount: 1)
        fixture.session.residentPreflightValidated = {
          do {
            if evict { _ = try await fixture.context.clear(handle) }
            else { try fixture.session.resize(to: .init(columns: 4, rows: 4)) }
          } catch { Issue.record(error) }
        }
        await #expect(throws: evict ? MetalContractError.residentVolumeEvicted : .presentationTargetDescriptorMismatch) {
          try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume, masking: masking),
            mode: .settled, residentMaskData: handle)
        }
        fixture.session.residentPreflightValidated = nil
        let after = await fixture.session.snapshot()
        #expect(after.submittedFrameTotal == 0 && after.residency.activeUseCount == 0)
        #expect(after.resources.activeReservationCount == 1 + (evict ? 0 : 1))
      }
    }
  #endif

  #if DEBUG
    @Test("session close waits for in-flight preflight and refuses its result")
    func closeDuringPreflight() async throws {
      try await withFixture { fixture in
        try fixture.session.selectResidentVolume(await fixture.context.publish(fixture.volume))
        let closure = CloseTask()
        fixture.session.residentPreflightValidated = {
          closure.task = Task { try await fixture.session.closeAndDrain() }
          while await fixture.session.snapshot().state == .open { await Task.yield() }
        }
        await #expect(throws: MetalContractError.residentVolumeSessionClosed) {
          try await fixture.session.preflightResidentPresentation(scene: scene(fixture.volume), mode: .settled)
        }
        fixture.session.residentPreflightValidated = nil
        let task = try #require(closure.task)
        let closed = try await task.value
        #expect(closed.state == .closed && closed.inFlightOperationCount == 0)
        #expect(closed.submittedFrameTotal == 0 && closed.residency.activeUseCount == 0)
      }
    }

    @MainActor private final class CloseTask {
      var task: Task<MetalRenderSessionSnapshot, any Error>?
    }
  #endif

  private struct Fixture {
    let context: MetalRenderContext
    let session: MetalRenderSession
    let volume: NativeScalarVolume
  }

  private func withFixture<Result: Sendable>(maximumBytes: UInt64 = 16 * 1_024 * 1_024,
    _ body: (Fixture) async throws -> Result) async throws -> Result {
    let context = try await MetalRenderContext(residencyIdentity: .init(opaqueIdentity: opaque(1)),
      ledgerIdentity: .init(opaqueIdentity: opaque(2)),
      resourceBudget: .init(maximumResidentBytes: maximumBytes, allocationGranularityBytes: 16_384))
    do {
      let device = try #require(MTLCreateSystemDefaultDevice())
      let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(),
        surfaceIdentity: .init(opaqueIdentity: opaque(3)), viewport: .init(columns: 8, rows: 8), device: device)
      target.setActive(false)
      let session = try context.makeSession(target: target, sessionIdentity: .init(opaqueIdentity: opaque(4)),
        presentationAuthorityIdentity: .init(opaqueIdentity: opaque(5)), policyConfiguration: .init(qualityRungs: [
          .init(sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 4096,
            maximumSamplesPerRay: 16, maximumTotalSamples: 65_536)],
          interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
          promotionEvidenceCount: 2, initialRungIndex: 0))
      let result = try await body(.init(context: context, session: session,
        volume: PH03Fixture.volume(dimensions: (2, 2, 2), values: Array(0..<8))))
      let closed = try await context.closeAndDrain()
      #expect(closed.resources.residentBytes == 0 && closed.residency.livePhysicalAllocationCount == 0)
      return result
    } catch { _ = try await context.closeAndDrain(); throw error }
  }

  private func verifyUnchanged(_ after: MetalRenderSessionSnapshot, _ before: MetalRenderSessionSnapshot) {
    #expect(after.resources == before.resources && after.residency == before.residency)
    #expect(after.submittedFrameTotal == before.submittedFrameTotal)
    #expect(after.presentedFrameTotal == before.presentedFrameTotal)
    #expect(after.failedSubmittedFrameTotal == before.failedSubmittedFrameTotal)
    #expect(after.inFlightOperationCount == before.inFlightOperationCount)
    #expect(after.policy == before.policy && after.execution == before.execution && after.presentation == before.presentation)
  }

  private func opaque(_ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    try .init(domain: .init("voxelia.tests.resident-presentation-preflight.v1"), canonicalPayload: [byte])
  }

  private func scene(_ volume: NativeScalarVolume, clipping: RenderVolumeClipping? = nil,
    masking: RenderVolumeMasking? = nil) throws -> RenderScene {
    try .init(volume: volume, camera: .init(nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
      columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
      viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2),
      transferFunction: .init(controlPoints: [.init(scalar: 0, value: .init(red: 0, green: 0, blue: 0, opacity: 0)),
        .init(scalar: 255, value: .init(red: 1, green: 1, blue: 1, opacity: 1))]),
      background: .init(red: 0, green: 0, blue: 0, opacity: 0), clipping: clipping, masking: masking)
  }

  private func maskData(_ volume: NativeScalarVolume, bits: UInt8) throws -> RenderVolumeMaskData {
    try .init(masks: [.init(packedBits: .init(copying: [bits], budget: .init(maximumBytes: 1)),
      geometry: volume.geometry, sourceIdentity: opaque(bits))], maximumMaskCount: 1, maximumPackedBytes: 1)
  }
}
