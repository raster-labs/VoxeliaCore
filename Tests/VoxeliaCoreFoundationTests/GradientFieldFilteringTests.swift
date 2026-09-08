// SPDX-License-Identifier: MIT

import Foundation
@unsafe @preconcurrency import Metal
import Testing
@unsafe @preconcurrency import QuartzCore
import VoxeliaExecution
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Explicit gradient-field filtering", .serialized)
struct GradientFieldFilteringTests {
  @Test("independent tensor convolution, exact constants and original source preservation")
  func convolutionOracle() throws {
    let dimensions = try VolumeDimensions(x: 9, y: 8, z: 7)
    let count = dimensions.voxelCount
    let values = (0..<count).map { Float(($0 * 47 + 13) % 251) - 125 }
    let filtered = try prepare(values, dimensions)
    #expect(Array(filtered.prefix(count)) == values)
    // Independently evaluate the full 7^3 tensor at interior and clamped
    // boundary positions. This does not share the separable implementation.
    let weights: [Double] = [1, 6, 15, 20, 15, 6, 1]
    for point in [(0, 0, 0), (8, 7, 6), (4, 4, 3), (2, 6, 5)] {
      var expected = 0.0
      for dz in -3...3 { for dy in -3...3 { for dx in -3...3 {
        let x = min(max(point.0 + dx, 0), 8)
        let y = min(max(point.1 + dy, 0), 7)
        let z = min(max(point.2 + dz, 0), 6)
        expected += Double(values[(z * 8 + y) * 9 + x])
          * weights[dx + 3] * weights[dy + 3] * weights[dz + 3] / 262_144
      } } }
      let observed = filtered[count + (point.2 * 8 + point.1) * 9 + point.0]
      #expect(abs(Double(observed) - expected) < 0.00001)
    }
    for value in [Float(0), 0.1, -127.25, Float.greatestFiniteMagnitude] {
      let constant = [Float](repeating: value, count: count)
      #expect(try prepare(constant, dimensions).allSatisfy { $0 == value })
    }
  }

  @Test("excluded centres stay excluded without contaminating included constant support")
  func exclusionsAndSmallAxes() throws {
    for size in [(2, 2, 2), (2, 5, 3), (9, 8, 7)] {
      let dimensions = try VolumeDimensions(x: size.0, y: size.1, z: size.2)
      let values = (0..<dimensions.voxelCount).map {
        $0 % 3 == 0 ? MetalScalarSampleEncoding.excluded : Float(37.25)
      }
      let output = try prepare(values, dimensions)
      for index in values.indices {
        #expect(output[index].bitPattern == values[index].bitPattern)
        #expect(output[values.count + index].bitPattern == values[index].bitPattern)
      }
    }
    #expect(throws: MetalContractError.resourceSizeOverflow) {
      try MetalGradientField.storedSampleCount(Int.max, filter: .binomialSevenTap)
    }
    #expect(throws: MetalContractError.residentVolumeAccountingMismatch) {
      var wrong = [Float](repeating: 1, count: 8)
      try unsafe wrong.withUnsafeMutableBufferPointer {
        try unsafe MetalGradientField.prepare(samples: $0,
          dimensions: VolumeDimensions(x: 2, y: 2, z: 2), filter: .binomialSevenTap)
      }
    }
  }

  @Test("filter selection binds policy and scene identities while default identities remain")
  func identities() throws {
    let historical = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1)
    let explicitNone = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      gradientFieldFilter: .none)
    let filtered = try policy(.binomialSevenTap)
    #expect(historical == explicitNone)
    #expect(historical.contentIdentity != filtered.contentIdentity)
    let volume = try source()
    let oldScene = try scene(volume, filter: .none)
    let newScene = try scene(volume, filter: .binomialSevenTap)
    #expect(oldScene.volume == newScene.volume)
    #expect(oldScene.transferFunction == newScene.transferFunction)
    #expect(oldScene.contentIdentity != newScene.contentIdentity)
    #expect(oldScene.presentationContentIdentity != newScene.presentationContentIdentity)
    #expect(MetalRefusalRegistry.identity(for: .residentGradientFieldMismatch).code == "VOX-MTL-041")
  }

  @Test("resident preflight accounts both planes and close balances one allocation")
  func residentAdmissionAndLifetime() async throws {
    let volume = try source(size: 24)
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger(1)
    let residency = await executor.makeVolumeResidency(identity: try MetalVolumeResidencyIdentity(
      opaqueIdentity: opaque(2)), ledger: ledger)
    let plain = try #require(await residency.preflight(volume).first)
    let filtered = try #require(await residency.preflight(volume,
      gradientFieldFilter: .binomialSevenTap).first)
    #expect(filtered.accountedBytes > plain.accountedBytes)
    #expect((await residency.snapshot()).lifetimePhysicalAllocationCount == 0)
    let handle = try await residency.publish(volume, gradientFieldFilter: .binomialSevenTap)
    #expect(handle.gradientFieldFilter == .binomialSevenTap)
    let snapshot = await residency.snapshot()
    #expect(snapshot.accountedResidentBytes == filtered.accountedBytes)
    #expect(snapshot.actualResidentBytes <= filtered.accountedBytes)
    #expect(snapshot.livePhysicalAllocationCount == 1)
    let token = try await residency.acquire(handle, expectedVolumeIdentity: volume.contentIdentity,
      expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
    let copied = try await copiedSamples(residency, token: token, count: volume.layout.dimensions.voxelCount * 2)
    let original = try (0..<volume.layout.dimensions.voxelCount).map { Float(try volume.storage.byte(at: $0)) }
    #expect(Array(copied.prefix(original.count)) == original)
    #expect(copied == (try prepare(original, volume.layout.dimensions)))
    try await residency.release(token)
    _ = try await residency.close()
    let closed = await residency.snapshot()
    #expect(closed.accountedResidentBytes == 0)
    #expect(closed.livePhysicalAllocationCount == 0)
    #expect(closed.lifetimePhysicalAllocationCount == closed.lifetimePhysicalReleaseCount)
    // A budget admitting only the old plane must refuse before allocation.
    let tightLedger = try self.ledger(3, maximumBytes: plain.accountedBytes)
    let tight = await executor.makeVolumeResidency(identity: try MetalVolumeResidencyIdentity(
      opaqueIdentity: opaque(4)), ledger: tightLedger)
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      try await tight.publish(volume, gradientFieldFilter: .binomialSevenTap)
    }
    #expect((await tight.snapshot()).lifetimePhysicalAllocationCount == 0)
    _ = try await tight.close()
  }

  @Test("nonresident shader changes illumination while preserving alpha exactly across camera motion")
  func alphaAndMotion() async throws {
    let volume = try source()
    for offset in [0.0, 0.375, 1.25] {
      let plain = try await render(volume, filter: .none, offset: offset)
      let filtered = try await render(volume, filter: .binomialSevenTap, offset: offset)
      #expect(plain.count == 16 * 16 * 4)
      #expect(plain.count == filtered.count)
      #expect(stride(from: 3, to: plain.count, by: 4).allSatisfy { plain[$0] == filtered[$0] })
      #expect(zip(plain, filtered).contains { abs($0 - $1) > 0.001 })
      #expect(filtered.allSatisfy { $0.isFinite && (0...1).contains($0) })
      #expect(try await render(volume, filter: .none, offset: offset) == plain)
    }
  }

  @MainActor
  @Test("session preflight follows the scene, missing fields refuse and replacement restores execution")
  func sessionBindingAndReplacement() async throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(),
      surfaceIdentity: RenderPresentationSurfaceIdentity(opaqueIdentity: opaque(10)),
      viewport: RenderViewport(columns: 16, rows: 16), device: device)
    target.setActive(false)
    let session = try await MetalRenderSession(target: target,
      sessionIdentity: ExecutionSessionIdentity(opaqueIdentity: opaque(11)),
      residencyIdentity: MetalVolumeResidencyIdentity(opaqueIdentity: opaque(12)),
      ledgerIdentity: ResourceLedgerIdentity(opaqueIdentity: opaque(13)),
      resourceBudget: ResourceBudget(maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16_384),
      presentationAuthorityIdentity: RenderPresentationAuthorityIdentity(opaqueIdentity: opaque(14)),
      policyConfiguration: RenderPolicyConfiguration(qualityRungs: [RenderQualityCommitment(
        sampleStepLength: 0.5, referenceSampleLength: 1, maximumPixelCount: 256,
        maximumSamplesPerRay: 32, maximumTotalSamples: 8192)],
        interactiveBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
        settledBudget: RenderPolicyDuration(nanoseconds: 1_000_000_000),
        promotionEvidenceCount: 2, initialRungIndex: 0), observationCapacity: 8)
    let volume = try source(size: 24)
    let scene = try scene(volume, filter: .binomialSevenTap)
    let preflight = try await session.preflightInitialResidentPresentation(scene: scene, mode: .settled)
    let plainScene = try self.scene(volume, filter: .none)
    let plainPreflight = try await session.preflightInitialResidentPresentation(scene: plainScene, mode: .settled)
    let preparedForLaterScene = try await session.preflightInitialResidentPresentation(
      scene: plainScene, mode: .settled, residentGradientFieldFilter: .binomialSevenTap)
    #expect(preparedForLaterScene.requestIdentity == plainPreflight.requestIdentity)
    #expect(preparedForLaterScene.residentVolume == preflight.residentVolume)
    #expect(preparedForLaterScene.transientFrame == plainPreflight.transientFrame)
    await #expect(throws: MetalContractError.residentGradientFieldMismatch) {
      try await session.preflightInitialResidentPresentation(scene: scene, mode: .settled,
        residentGradientFieldFilter: RenderGradientFieldFilter.none)
    }
    let plain = try await session.preflightResidentVolume(volume)
    #expect(preflight.residentVolume.accountedBytes > plain.accountedBytes)
    #expect((await session.snapshot()).resources.activeReservationCount == 0)
    let original = try await session.publish(volume)
    await #expect(throws: MetalContractError.residentGradientFieldMismatch) {
      try await session.submit(scene: scene, mode: .settled)
    }
    #expect((await session.snapshot()).residency.activeUseCount == 0)
    let replacement = try await session.publish(volume, replacementPolicy: .replaceExisting,
      gradientFieldFilter: .binomialSevenTap)
    #expect(replacement.contentIdentity != original.contentIdentity)
    #expect((await session.snapshot()).residency.accountedResidentBytes == preflight.residentVolume.accountedBytes)
    // The correct field executes the march and reaches the intentionally
    // inactive surface. The missing-field refusal cannot be bypassed.
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(scene: scene, mode: .settled)
    }
    await #expect(throws: MetalContractError.presentationTargetInactive) {
      try await session.submit(scene: plainScene, mode: .settled)
    }
    let closed = try await session.closeAndDrain()
    #expect(closed.resources.residentBytes == 0)
    #expect(closed.resources.activeReservationCount == 0)
    #expect(closed.residency.livePhysicalAllocationCount == 0)
    #expect(closed.residency.lifetimePhysicalAllocationCount == 2)
    #expect(closed.residency.lifetimePhysicalReleaseCount == 2)
  }

  private func prepare(_ values: [Float], _ dimensions: VolumeDimensions) throws -> [Float] {
    var output = values + [Float](repeating: 0, count: values.count)
    try unsafe output.withUnsafeMutableBufferPointer {
      try unsafe MetalGradientField.prepare(samples: $0, dimensions: dimensions, filter: .binomialSevenTap)
    }
    return output
  }

  private func copiedSamples(_ residency: MetalVolumeResidency,
    token: MetalResidentVolumeUseToken, count: Int) async throws -> [Float] {
    let lease = try await residency.borrow(token)
    return unsafe Array(UnsafeBufferPointer(start: lease.buffer.buffer.contents()
      .bindMemory(to: Float.self, capacity: count), count: count))
  }

  private func opaque(_ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(domain: try VoxeliaDigestDomain("voxelia.tests.gradient-field.v1"),
      canonicalPayload: [byte])
  }

  private func ledger(_ byte: UInt8, maximumBytes: UInt64 = 16 * 1_024 * 1_024) throws -> BoundedResourceLedger {
    BoundedResourceLedger(ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity: opaque(byte)),
      budget: try ResourceBudget(maximumResidentBytes: maximumBytes, allocationGranularityBytes: 16_384))
  }

  private func source(size: Int = 16) throws -> NativeScalarVolume {
    try PH03Fixture.volume(dimensions: (size, size, size),
      values: (0..<(size * size * size)).map { UInt8(($0 * 47 + 13) % 251) })
  }

  private func policy(_ filter: RenderGradientFieldFilter) throws -> RenderHeadlightPolicy {
    try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1,
      gradientFieldFilter: filter)
  }

  private func scene(_ volume: NativeScalarVolume, filter: RenderGradientFieldFilter,
    offset: Double = 0) throws -> RenderScene {
    try RenderScene(volume: volume, camera: ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(x: offset, y: offset * 0.5, z: -0.5),
      columnDirection: UnitVector3D(x: 1, y: 0, z: 0), rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
      viewDirection: UnitVector3D(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 16),
      transferFunction: RenderTransferFunction(controlPoints: [
        RenderTransferControlPoint(scalar: 0, value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)),
        RenderTransferControlPoint(scalar: 255, value: RenderLinearRGBA(red: 0.8, green: 0.6, blue: 0.4, opacity: 0.2)),
      ]), background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0),
      lighting: .physicalGradientHeadlight, headlightPolicy: policy(filter))
  }

  private func render(_ volume: NativeScalarVolume, filter: RenderGradientFieldFilter,
    offset: Double) async throws -> [Double] {
    let request = try RenderRequest(scene: scene(volume, filter: filter, offset: offset),
      viewport: RenderViewport(columns: 16, rows: 16), quality: RenderQualityCommitment(
        sampleStepLength: 0.5, referenceSampleLength: 1, maximumPixelCount: 256,
        maximumSamplesPerRay: 32, maximumTotalSamples: 8192),
      outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    let executor = try MetalVolumeExecutor()
    let observed = try await executor.execute(request: request, ledger: ledger(5),
      reservationIdentity: ResourceReservationIdentity(opaqueIdentity: opaque(6)))
    guard case .offscreenReadback(let result) = observed.result.output else {
      throw MetalContractError.readbackValueInvalid
    }
    return try stride(from: 0, to: result.storage.count, by: 8).map { offset in
      var bits: UInt64 = 0
      for byte in 0..<8 { bits |= UInt64(try result.storage.byte(at: offset + byte)) << (byte * 8) }
      return Double(bitPattern: bits)
    }
  }
}
