// SPDX-License-Identifier: MIT

import Foundation
import Testing
@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

/// Presentation reconstruction successor: a quality commitment may carry an
/// edge-clamped box-average radius that the presentation pass applies while
/// it maps the ray raster onto the drawable. Rays, readbacks and every
/// historical identity are unchanged.
@Suite("Presentation reconstruction", .serialized)
struct PresentationReconstructionTests {
  // MARK: - Contract

  @Test("commitment validates the radius and is identity-bearing only when committed")
  func commitmentContract() throws {
    let historical = try Self.commitment()
    let zero = try Self.commitment(radius: 0)
    #expect(historical.presentationReconstructionRadius == 0)
    #expect(zero == historical)
    #expect(zero.contentIdentity == historical.contentIdentity)

    let one = try Self.commitment(radius: 1)
    let two = try Self.commitment(radius: 2)
    #expect(one.presentationReconstructionRadius == 1)
    #expect(one.contentIdentity != historical.contentIdentity)
    #expect(one.contentIdentity != two.contentIdentity)
    #expect(RenderQualityCommitment.maximumPresentationReconstructionRadius == 4)
    _ = try Self.commitment(radius: 4)
    for radius in [-1, 5, Int.max, Int.min] {
      #expect(throws: RenderingContractError.invalidPresentationReconstruction) {
        try Self.commitment(radius: radius)
      }
    }
    #expect(
      RenderingRefusalRegistry.identity(for: .invalidPresentationReconstruction).code
        == "VOX-REN-052"
    )
    #expect(
      RenderingRefusalRegistry.identity(
        for: .presentationReconstructionRequiresPresentationOnly
      ).code == "VOX-REN-053"
    )
  }

  @Test("a reconstruction is admitted only for a presentation-only request")
  func requestIntentContract() throws {
    let fixture = try Fixture.make()
    let reconstructed = try Self.commitment(radius: 1)
    let presented = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: reconstructed,
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(presented.quality.presentationReconstructionRadius == 1)
    let plain = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: Self.commitment(radius: 0),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(plain.contentIdentity != presented.contentIdentity)
    for intent in [RenderOutputIntent.offscreenReadback, .presentationAndReadback] {
      #expect(
        throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly
      ) {
        try RenderRequest(
          scene: fixture.scene,
          viewport: fixture.viewport,
          quality: reconstructed,
          outputProfile: .linearPremultipliedRGBA64,
          outputIntent: intent
        )
      }
      // Radius zero keeps every readback request admissible.
      _ = try RenderRequest(
        scene: fixture.scene,
        viewport: fixture.viewport,
        quality: Self.commitment(radius: 0),
        outputProfile: .linearPremultipliedRGBA64,
        outputIntent: intent
      )
    }
  }

  @Test("a higher quality rung never reconstructs more than a lower one")
  func rungOrder() throws {
    let lower = try RenderQualityCommitment(
      sampleStepLength: 1,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 100,
      maximumTotalSamples: 100_000,
      presentationReconstructionRadius: 1
    )
    let higherSmoother = try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 200,
      maximumTotalSamples: 200_000,
      presentationReconstructionRadius: 2
    )
    let higherSharper = try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 200,
      maximumTotalSamples: 200_000,
      presentationReconstructionRadius: 0
    )
    let budget = try RenderPolicyDuration(nanoseconds: 1_000_000)
    let lowerBlended = try RenderQualityCommitment(
      sampleStepLength: 1,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 100,
      maximumTotalSamples: 100_000,
      presentationReconstructionRadius: 1,
      presentationHistoryWeight: 0.5
    )
    let higherMoreBlended = try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 1_000,
      maximumSamplesPerRay: 200,
      maximumTotalSamples: 200_000,
      presentationReconstructionRadius: 1,
      presentationHistoryWeight: 0.6
    )
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try RenderPolicyConfiguration(
        qualityRungs: [lowerBlended, higherMoreBlended],
        interactiveBudget: budget,
        settledBudget: budget,
        promotionEvidenceCount: 1,
        initialRungIndex: 0
      )
    }
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try RenderPolicyConfiguration(
        qualityRungs: [lower, higherSmoother],
        interactiveBudget: budget,
        settledBudget: budget,
        promotionEvidenceCount: 1,
        initialRungIndex: 0
      )
    }
    let ordered = try RenderPolicyConfiguration(
      qualityRungs: [lower, higherSharper],
      interactiveBudget: budget,
      settledBudget: budget,
      promotionEvidenceCount: 1,
      initialRungIndex: 0
    )
    #expect(ordered.qualityRungs.count == 2)
  }

  @Test("shader and executor carry the governed reconstruction contract")
  func governedSourceContract() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let shader = try String(
      contentsOf: root.appendingPathComponent("Shaders/VoxeliaVolume.metal"),
      encoding: .utf8
    )
    for token in [
      "const uint reconstructionRadius = counts[1].w;",
      "if (reconstructionRadius == 0u) {",
      "const int radius = int(min(reconstructionRadius, 4u));",
      "accumulated / neighbourCount",
      "const float historyWeight = vectors[9].z;",
      "reconstructed = mix(reconstructed, history[index], historyWeight);",
      "history[index] = reconstructed;",
    ] {
      #expect(shader.contains(token), "missing shader token: \(token)")
    }
    let executor = try String(
      contentsOf: root.appendingPathComponent("Sources/VoxeliaMetal/MetalVolumeExecutor.swift"),
      encoding: .utf8
    )
    for token in [
      "SIMD4(columns, rows, sampleCount, reconstructionRadius)",
      "exactly: request.quality.presentationReconstructionRadius",
      "policyRow.z = Float(quality.presentationHistoryWeight)",
      "encoder.setFragmentBuffer(history ?? frame.outputBuffer, offset: 0, index: 3)",
    ] {
      #expect(executor.contains(token), "missing executor token: \(token)")
    }
    // Both the transient and the resident preparation paths pack the radius.
    let packingSites = executor.components(
      separatedBy: "exactly: request.quality.presentationReconstructionRadius"
    ).count - 1
    #expect(packingSites == 2, "packing sites: \(packingSites)")
  }

  // MARK: - GPU witness

  @Test("the staged presentation fragment reproduces the box average and passes radius zero unchanged")
  func presentationFragmentWitness() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let columns = 24
    let rows = 16
    // Deterministic pseudo-random raster (linear congruential); no imaging
    // material.
    var state: UInt32 = 0x2468_ACE1
    var pixels = [SIMD4<Float>]()
    pixels.reserveCapacity(columns * rows)
    for _ in 0..<(columns * rows) {
      var channels = [Float]()
      for _ in 0..<4 {
        state = state &* 1_664_525 &+ 1_013_904_223
        channels.append(Float(state >> 8) / Float(1 << 24))
      }
      pixels.append(SIMD4(channels[0], channels[1], channels[2], channels[3]))
    }
    let harness = try FragmentHarness(device: device)
    let identity = try harness.present(pixels: pixels, columns: columns, rows: rows, radius: 0)
    // The fragment returns half precision: one part in a thousand.
    let halfRounding: Float = 0.001
    let identityError = Self.maximumError(identity, pixels)
    #expect(identityError <= halfRounding, "radius zero must pass through: \(identityError)")
    let identitySpread = Self.spread(identity)
    for radius in 1...2 {
      let presented = try harness.present(
        pixels: pixels, columns: columns, rows: rows, radius: UInt32(radius)
      )
      let expected = Self.boxAverage(pixels, columns: columns, rows: rows, radius: radius)
      let error = Self.maximumError(presented, expected)
      #expect(error <= 2 * halfRounding, "radius \(radius) maximum error: \(error)")
      let spread = Self.spread(presented)
      #expect(spread < identitySpread / 2, "radius \(radius) spread \(spread) vs \(identitySpread)")
      let meanShift = abs(Self.mean(presented) - Self.mean(identity))
      #expect(meanShift < 0.02, "radius \(radius) mean shift \(meanShift)")
    }
  }

  // MARK: - Temporal history

  @Test("history weight validates, is identity-bearing only when committed and keeps the D-97 identities")
  func historyWeightContract() throws {
    let radiusOnly = try Self.commitment(radius: 1)
    let radiusOnlyExplicit = try Self.commitment(radius: 1, historyWeight: 0)
    #expect(radiusOnlyExplicit == radiusOnly)
    #expect(radiusOnlyExplicit.contentIdentity == radiusOnly.contentIdentity)
    let explicitZero = try Self.commitment(radius: 0, historyWeight: 0)
    let historical = try Self.commitment()
    #expect(explicitZero == historical)
    let blended = try Self.commitment(radius: 1, historyWeight: 0.5)
    #expect(blended.presentationHistoryWeight == 0.5)
    #expect(blended.presentsReconstruction)
    #expect(blended.contentIdentity != radiusOnly.contentIdentity)
    let temporalOnly = try Self.commitment(radius: 0, historyWeight: 0.5)
    #expect(temporalOnly.presentsReconstruction)
    #expect(temporalOnly.contentIdentity != blended.contentIdentity)
    #expect(temporalOnly.contentIdentity != historical.contentIdentity)
    #expect(!historical.presentsReconstruction)
    let lighter = try Self.commitment(radius: 1, historyWeight: 0.34)
    #expect(blended.contentIdentity != lighter.contentIdentity)
    for weight in [-0.1, 1.0, 1.5, Double.nan, Double.infinity] {
      #expect(throws: RenderingContractError.invalidPresentationReconstruction) {
        try Self.commitment(radius: 1, historyWeight: weight)
      }
    }
    let fixture = try Fixture.make()
    _ = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: temporalOnly,
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    for intent in [RenderOutputIntent.offscreenReadback, .presentationAndReadback] {
      #expect(
        throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly
      ) {
        try RenderRequest(
          scene: fixture.scene,
          viewport: fixture.viewport,
          quality: temporalOnly,
          outputProfile: .linearPremultipliedRGBA64,
          outputIntent: intent
        )
      }
    }
    #expect(
      MetalRefusalRegistry.identity(for: .presentationHistoryUnavailable).code == "VOX-MTL-038"
    )
  }

  @Test("the staged fragment blends the committed history share and writes the history back")
  func presentationHistoryWitness() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let columns = 24
    let rows = 16
    let first = Self.pseudoRandomRaster(count: columns * rows, seed: 0x2468_ACE1)
    let second = Self.pseudoRandomRaster(count: columns * rows, seed: 0x1357_9BDF)
    let harness = try FragmentHarness(device: device)
    let history = try harness.makeSharedBuffer(
      [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: columns * rows)
    )
    let halfRounding: Float = 0.001
    // First frame of an interaction: nothing to blend, the raster is kept.
    let opening = try harness.present(
      pixels: first, columns: columns, rows: rows, radius: 0,
      historyWeight: 0.5, historyPresented: false, history: history
    )
    #expect(Self.maximumError(opening, first) <= halfRounding)
    #expect(Self.maximumError(harness.contents(of: history, count: columns * rows), first) == 0)
    // Second frame: half of the kept raster, half of the new one; history follows.
    let blended = try harness.present(
      pixels: second, columns: columns, rows: rows, radius: 0,
      historyWeight: 0.5, historyPresented: true, history: history
    )
    let expected = (0..<(columns * rows)).map { 0.5 * first[$0] + 0.5 * second[$0] }
    #expect(Self.maximumError(blended, expected) <= 2 * halfRounding)
    let kept = harness.contents(of: history, count: columns * rows)
    #expect(Self.maximumError(kept, expected) <= 1e-6)
    // A commitment without a history weight never reads or writes the history.
    let spatialOnly = try harness.present(
      pixels: second, columns: columns, rows: rows, radius: 1,
      historyWeight: 0, historyPresented: true, history: history
    )
    let box = Self.boxAverage(second, columns: columns, rows: rows, radius: 1)
    #expect(Self.maximumError(spatialOnly, box) <= 2 * halfRounding)
    #expect(Self.maximumError(harness.contents(of: history, count: columns * rows), kept) == 0)
    // Spatial and temporal reconstruction compose: box first, then blend.
    let composed = try harness.present(
      pixels: second, columns: columns, rows: rows, radius: 1,
      historyWeight: 0.25, historyPresented: true, history: history
    )
    let composedExpected = (0..<(columns * rows)).map { 0.75 * box[$0] + 0.25 * kept[$0] }
    #expect(Self.maximumError(composed, composedExpected) <= 2 * halfRounding)
  }

  @Test("the history raster reserves in the ledger, re-allocates on a viewport change and releases to zero")
  func historyLedgerContract() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let ledger = BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.presentation-history.ledger.v1", 1)
      ),
      budget: try ResourceBudget(maximumResidentBytes: 1 << 20, allocationGranularityBytes: 4_096)
    )
    let history = MetalPresentationHistory(
      reservationIdentity: try ResourceReservationIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.presentation-history.reservation.v1", 1)
      )
    )
    #expect(!history.isAllocated)
    #expect(!history.holdsPresentedRaster)
    let small = try RenderViewport(columns: 32, rows: 16)
    let raster = try await history.prepare(viewport: small, device: device, ledger: ledger)
    #expect(history.isAllocated)
    #expect(history.allocatedViewport == small)
    #expect(!history.holdsPresentedRaster)
    var resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 1)
    let smallBytes = try MetalPresentationHistory.requiredBytes(for: small)
    #expect(resources.residentBytes >= smallBytes)
    let fixture = try Fixture.make()
    history.markPresented(
      camera: fixture.scene.camera,
      contentIdentity: fixture.scene.presentationContentIdentity
    )
    #expect(history.holdsPresentedRaster)
    #expect(history.presentedRasterCamera == fixture.scene.camera)
    #expect(
      history.presentedRaster(of: fixture.scene.presentationContentIdentity)
        == fixture.scene.camera
    )
    #expect(history.presentedRaster(of: fixture.scene.volume.contentIdentity) == nil)
    let same = try await history.prepare(viewport: small, device: device, ledger: ledger)
    let keptRaster = ObjectIdentifier(same as AnyObject) == ObjectIdentifier(raster as AnyObject)
    #expect(keptRaster)
    #expect(history.holdsPresentedRaster)
    history.reset()
    #expect(!history.holdsPresentedRaster)
    #expect(history.presentedRasterCamera == nil)
    #expect(history.isAllocated)
    let wide = try RenderViewport(columns: 48, rows: 16)
    let replaced = try await history.prepare(viewport: wide, device: device, ledger: ledger)
    let replacedRaster = ObjectIdentifier(replaced as AnyObject) != ObjectIdentifier(raster as AnyObject)
    #expect(replacedRaster)
    #expect(history.allocatedViewport == wide)
    resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 1)
    try await history.release(ledger: ledger)
    #expect(!history.isAllocated)
    #expect(history.allocatedViewport == nil)
    resources = await ledger.snapshot()
    #expect(resources.activeReservationCount == 0)
    #expect(resources.residentBytes == 0)
    #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    try await history.release(ledger: ledger)
    // A raster beyond the budget refuses with the resident budget refusal.
    let tiny = BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: Self.opaque("voxelia.tests.presentation-history.ledger.v1", 2)
      ),
      budget: try ResourceBudget(maximumResidentBytes: 4_096, allocationGranularityBytes: 4_096)
    )
    await #expect(throws: MetalContractError.residentVolumeBudgetExceeded) {
      _ = try await history.prepare(viewport: wide, device: device, ledger: tiny)
    }
    #expect(!history.isAllocated)
  }

  // MARK: - Helpers


  // MARK: - Presentation raster mapping successor

  @Test("cubic B-spline is explicit, identity-bound, mapped and presentation-only")
  func cubicBSplineContract() throws {
    let raster = try RenderViewport(columns: 4, rows: 2)
    let historical = try Self.mapped(rayRaster: raster)
    let explicitFalse = try Self.mapped(rayRaster: raster, cubicBSpline: false)
    let smoothed = try Self.mapped(rayRaster: raster, cubicBSpline: true)
    #expect(historical == explicitFalse)
    #expect(historical.contentIdentity == explicitFalse.contentIdentity)
    #expect(smoothed.contentIdentity != historical.contentIdentity)
    #expect(smoothed.usesCubicBSplineReconstruction)
    #expect(smoothed.presentationHistoryWeight == 0)
    #expect(!smoothed.retainsPresentationHistory)
    #expect(throws: RenderingContractError.invalidPresentationRayRaster) {
      try Self.mapped(cubicBSpline: true)
    }
    let fixture = try Fixture.make()
    #expect(throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly) {
      try RenderRequest(
        scene: fixture.scene, viewport: fixture.viewport, quality: smoothed,
        outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback
      )
    }
  }

  @Test("staged cubic B-spline matches an independent convolution oracle at edges and unit axes")
  func cubicBSplineOracle() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let harness = try FragmentHarness(device: device)
    for shape in [(5, 4, 11, 9), (1, 1, 7, 3), (1, 4, 3, 7), (4, 1, 7, 3), (5, 4, 5, 4)] {
      let (width, height, presentedWidth, presentedHeight) = shape
      let pixels = (0..<(width * height)).map { index in
        let alpha = Float((index * 7 + 3) % 11) / 10
        return SIMD4(alpha * 0.2, alpha * 0.4, alpha * 0.8, alpha)
      }
      let observed = try harness.present(
        pixels: pixels, columns: width, rows: height, radius: 8,
        presentationColumns: presentedWidth, presentationRows: presentedHeight
      )
      let expected = Self.bsplineOracle(
        pixels, width: width, height: height,
        presentedWidth: presentedWidth, presentedHeight: presentedHeight
      )
      #expect(Self.maximumError(observed, expected) <= 1e-3)
      for value in observed {
        #expect(value.x >= 0 && value.x <= value.w)
        #expect(value.y >= 0 && value.y <= value.w)
        #expect(value.z >= 0 && value.z <= value.w && value.w <= 1)
      }
    }
  }

  @Test("resident packing selects smoothing without changing rays, controls or allocation")
  func cubicBSplineResidentPacking() async throws {
    let fixture = try Fixture.make()
    let raster = try RenderViewport(columns: 4, rows: 2)
    let executor = try MetalVolumeExecutor()
    func request(_ smoothed: Bool) throws -> RenderRequest {
      try RenderRequest(
        scene: fixture.scene, viewport: fixture.viewport,
        quality: Self.mapped(rayRaster: raster, cubicBSpline: smoothed),
        outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly
      )
    }
    let plain = try await executor.prepareResident(request(false))
    let smooth = try await executor.prepareResident(request(true))
    #expect(smooth.controlRows == plain.controlRows)
    #expect(smooth.vectors == plain.vectors)
    #expect(smooth.counts[0] == plain.counts[0])
    #expect(smooth.counts[2] == plain.counts[2])
    #expect(smooth.counts[1].x == plain.counts[1].x)
    #expect(smooth.counts[1].y == plain.counts[1].y)
    #expect(smooth.counts[1].z == plain.counts[1].z)
    #expect(smooth.counts[1].w == 8 && plain.counts[1].w == 0)
    let plainBytes = try await executor.modeledResidentPresentationRequestedBytes(
      request: request(false), perAllocationGranularityBytes: 4_096
    )
    let smoothBytes = try await executor.modeledResidentPresentationRequestedBytes(
      request: request(true), perAllocationGranularityBytes: 4_096
    )
    #expect(plainBytes == smoothBytes)
  }

  @Test("current-frame smoothing attenuates alternating rays without retaining a previous image")
  func cubicBSplineNoHistory() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let harness = try FragmentHarness(device: device)
    let pixels = (0..<49).map { index in
      SIMD4<Float>(repeating: (index % 7 + index / 7) % 2 == 0 ? 0 : 1)
    }
    let history = try harness.makeSharedBuffer([SIMD4<Float>](repeating: SIMD4(repeating: 9), count: 49))
    let smoothed = try harness.present(
      pixels: pixels, columns: 7, rows: 7, radius: 8, history: history
    )
    // The central checkerboard amplitude after a separable cubic B-spline is 1/9.
    #expect(abs(smoothed[24].x - 4.0 / 9.0) < 1e-3)
    #expect(abs(smoothed[25].x - 5.0 / 9.0) < 1e-3)
    let clear = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: 49)
    let next = try harness.present(
      pixels: clear, columns: 7, rows: 7, radius: 8, history: history
    )
    #expect(Self.maximumError(next, clear) == 0)
    #expect(harness.contents(of: history, count: 49).allSatisfy { $0 == SIMD4(repeating: 9) })
    let restored = try harness.present(pixels: pixels, columns: 7, rows: 7, radius: 0)
    #expect(Self.maximumError(restored, pixels) == 0)
  }

  @Test("edge-preserving reconstruction is explicit, identity-bound and storage-neutral")
  func edgePreservingContractAndPacking() async throws {
    let fixture = try Fixture.make()
    let raster = try RenderViewport(columns: 4, rows: 2)
    let historical = try Self.mapped(rayRaster: raster, cubicBSpline: true)
    let explicitFalse = try Self.mapped(rayRaster: raster, cubicBSpline: true, edgePreserving: false)
    let filtered = try Self.mapped(rayRaster: raster, cubicBSpline: true, edgePreserving: true)
    #expect(historical == explicitFalse)
    #expect(filtered.contentIdentity != historical.contentIdentity)
    #expect(filtered.usesEdgePreservingReconstruction)
    #expect(filtered.presentationHistoryWeight == 0 && !filtered.retainsPresentationHistory)
    #expect(throws: RenderingContractError.invalidPresentationReconstruction) {
      try Self.mapped(rayRaster: raster, edgePreserving: true)
    }
    #expect(throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly) {
      try RenderRequest(scene: fixture.scene, viewport: fixture.viewport, quality: filtered,
        outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
    }
    func request(_ quality: RenderQualityCommitment) throws -> RenderRequest {
      try RenderRequest(scene: fixture.scene, viewport: fixture.viewport, quality: quality,
        outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
    }
    let executor = try MetalVolumeExecutor()
    let plain = try await executor.prepareResident(request(historical))
    let smooth = try await executor.prepareResident(request(filtered))
    #expect(plain.vectors == smooth.vectors && plain.controlRows == smooth.controlRows)
    #expect(plain.counts[0] == smooth.counts[0] && plain.counts[2] == smooth.counts[2])
    #expect(plain.counts[1].x == smooth.counts[1].x && plain.counts[1].y == smooth.counts[1].y)
    #expect(plain.counts[1].z == smooth.counts[1].z)
    #expect(plain.counts[1].w == 8 && smooth.counts[1].w == 9)
    let originalBytes = try await executor.modeledResidentPresentationRequestedBytes(
      request: request(historical), perAllocationGranularityBytes: 4096)
    let filteredBytes = try await executor.modeledResidentPresentationRequestedBytes(
      request: request(filtered), perAllocationGranularityBytes: 4096)
    #expect(originalBytes == filteredBytes)
  }

  @Test("edge-preserving reconstruction matches an independent oracle and retains cubic alpha exactly")
  func edgePreservingOracle() throws {
    let harness = try FragmentHarness(device: #require(MTLCreateSystemDefaultDevice()))
    for (width, height, presentedWidth, presentedHeight) in
      [(7, 6, 13, 11), (1, 1, 7, 3), (1, 6, 4, 9), (7, 1, 9, 4), (7, 6, 7, 6)] {
      let pixels = (0..<(width * height)).map { index in
        let alpha: Float = index % 7 == 0 ? 0.4 : 1
        let shade = Float(index % 3) * 0.025 + 0.6
        return SIMD4(alpha * shade, alpha * shade * 0.8, alpha * shade * 0.6, alpha)
      }
      let baseline = try harness.present(pixels: pixels, columns: width, rows: height, radius: 8,
        presentationColumns: presentedWidth, presentationRows: presentedHeight)
      let observed = try harness.present(pixels: pixels, columns: width, rows: height, radius: 9,
        presentationColumns: presentedWidth, presentationRows: presentedHeight)
      let expected = Self.edgeOracle(pixels, width: width, height: height,
        presentedWidth: presentedWidth, presentedHeight: presentedHeight)
      #expect(Self.maximumError(observed, expected) <= 1e-3)
      for (value, previous) in zip(observed, baseline) {
        #expect(value.w == previous.w)
        #expect(value.x >= 0 && value.x <= value.w)
        #expect(value.y >= 0 && value.y <= value.w)
        #expect(value.z >= 0 && value.z <= value.w)
      }
    }
  }

  @Test("small alternating shades are attenuated while contrast edges and constant fields remain bounded")
  func edgePreservingContrast() throws {
    let harness = try FragmentHarness(device: #require(MTLCreateSystemDefaultDevice()))
    let pixels = (0..<225).map { index in
      let base: Float = index % 15 < 8 ? 0.3 : 0.8
      let shade = base + (index / 15 % 2 == 0 ? 0.03 : -0.03)
      return SIMD4(shade, shade, shade, 1)
    }
    let baseline = try harness.present(pixels: pixels, columns: 15, rows: 15, radius: 8)
    let filtered = try harness.present(pixels: pixels, columns: 15, rows: 15, radius: 9)
    #expect(abs(filtered[7 * 15 + 4].x - filtered[8 * 15 + 4].x)
      < abs(baseline[7 * 15 + 4].x - baseline[8 * 15 + 4].x))
    #expect(filtered[7 * 15 + 9].x - filtered[7 * 15 + 6].x > 0.45)
    #expect(filtered.allSatisfy { $0.x >= 0.269 && $0.x <= 0.831 && $0.w == 1 })
    let constant = [SIMD4<Float>](repeating: SIMD4(0.25, 0.125, 0.5, 0.75), count: 225)
    let unchanged = try harness.present(pixels: constant, columns: 15, rows: 15, radius: 9)
    #expect(Self.maximumError(unchanged, constant) == 0)
  }

  @Test("edge-preserving reconstruction never reads or retains an earlier camera frame")
  func edgePreservingHasNoHistory() throws {
    let harness = try FragmentHarness(device: #require(MTLCreateSystemDefaultDevice()))
    let history = try harness.makeSharedBuffer([SIMD4<Float>](repeating: SIMD4(repeating: 9), count: 49))
    let pattern = (0..<49).map { SIMD4<Float>(Float($0 % 3) / 10 + 0.4, 0.3, 0.2, 1) }
    let first = try harness.present(pixels: pattern, columns: 7, rows: 7, radius: 9, history: history)
    let clear = [SIMD4<Float>](repeating: .zero, count: 49)
    let next = try harness.present(pixels: clear, columns: 7, rows: 7, radius: 9, history: history)
    let repeated = try harness.present(pixels: pattern, columns: 7, rows: 7, radius: 9, history: history)
    #expect(Self.maximumError(clear, next) == 0 && first == repeated)
    #expect(harness.contents(of: history, count: 49).allSatisfy { $0 == SIMD4(repeating: 9) })
  }

  private static func edgeOracle(
    _ pixels: [SIMD4<Float>], width: Int, height: Int,
    presentedWidth: Int, presentedHeight: Int
  ) -> [SIMD4<Float>] {
    let centres = bsplineOracle(pixels, width: width, height: height,
      presentedWidth: presentedWidth, presentedHeight: presentedHeight)
    func basis(_ distance: Double) -> Double {
      zip([1.0, -4, 6, -4, 1], 0...4).reduce(0) { sum, term in
        sum + term.0 * pow(max(0, distance + 2 - Double(term.1)), 3) / 6
      }
    }
    return centres.enumerated().map { index, centre in
      let x = Double(index % presentedWidth) * Double(width - 1) / Double(max(1, presentedWidth - 1))
      let y = Double(index / presentedWidth) * Double(height - 1) / Double(max(1, presentedHeight - 1))
      var sum = SIMD3<Double>.zero
      var total = 0.0
      for row in (Int(floor(y)) - 2)...(Int(floor(y)) + 3) {
        for column in (Int(floor(x)) - 2)...(Int(floor(x)) + 3) {
          let sample = pixels[min(max(column, 0), width - 1) + min(max(row, 0), height - 1) * width]
          let delta = SIMD4<Double>(sample) - SIMD4<Double>(centre)
          let colourDistance = (delta.x * delta.x + delta.y * delta.y + delta.z * delta.z) / (3 * 0.12 * 0.12)
          let coverageDistance = delta.w * delta.w / (0.05 * 0.05)
          let range = max(0, 1 - colourDistance - coverageDistance)
          let weight = basis((x - Double(column)) / 1.5) * basis((y - Double(row)) / 1.5) * range * range
          sum += SIMD3(Double(sample.x), Double(sample.y), Double(sample.z)) * weight
          total += weight
        }
      }
      guard total > 0 else { return centre }
      let colour = sum / total
      return SIMD4(min(Float(colour.x), centre.w), min(Float(colour.y), centre.w),
        min(Float(colour.z), centre.w), centre.w)
    }
  }

  /// Independent cardinal B-spline oracle: convolution of four unit boxes,
  /// evaluated as alternating positive-part cubes, not the shader's pieces.
  private static func bsplineOracle(
    _ pixels: [SIMD4<Float>], width: Int, height: Int,
    presentedWidth: Int, presentedHeight: Int
  ) -> [SIMD4<Float>] {
    func weight(_ distance: Double) -> Double {
      zip([1.0, -4, 6, -4, 1], 0...4).reduce(0) { sum, term in
        sum + term.0 * pow(max(0, distance + 2 - Double(term.1)), 3) / 6
      }
    }
    return (0..<(presentedWidth * presentedHeight)).map { index in
      let x = Double(index % presentedWidth) * Double(width - 1) / Double(max(1, presentedWidth - 1))
      let y = Double(index / presentedWidth) * Double(height - 1) / Double(max(1, presentedHeight - 1))
      var result = SIMD4<Double>(repeating: 0)
      for row in (Int(floor(y)) - 1)...(Int(floor(y)) + 2) {
        for column in (Int(floor(x)) - 1)...(Int(floor(x)) + 2) {
          let pixel = pixels[min(max(column, 0), width - 1) + min(max(row, 0), height - 1) * width]
          result += SIMD4<Double>(pixel) * weight(x - Double(column)) * weight(y - Double(row))
        }
      }
      return SIMD4<Float>(result)
    }
  }

  @Test("ray raster, motion scale and retention validate and bind the v4 identity only when committed")
  func rasterMappingContract() throws {
    let historicalBlended = try Self.commitment(historyWeight: 0.5)
    let plainV4Shape = try Self.mapped(weight: 0.5)
    #expect(plainV4Shape == historicalBlended)
    #expect(plainV4Shape.contentIdentity == historicalBlended.contentIdentity)
    let raster = try RenderViewport(columns: 4, rows: 2)
    let mapped = try Self.mapped(rayRaster: raster)
    let mappedRetaining = try Self.mapped(rayRaster: raster, retains: true)
    let retainingOnly = try Self.mapped(retains: true)
    let motion = try Self.mapped(weight: 0.5, motionScale: 6)
    let identities = [
      historicalBlended.contentIdentity, mapped.contentIdentity,
      mappedRetaining.contentIdentity, retainingOnly.contentIdentity,
      motion.contentIdentity, try Self.commitment().contentIdentity,
    ]
    #expect(Set(identities).count == identities.count)
    #expect(mapped.presentationRayRaster == raster)
    #expect(mapped.mapsPresentation)
    #expect(!mapped.presentsReconstruction)
    #expect(retainingOnly.mapsPresentation)
    #expect(try Self.mapped(rayRaster: raster).contentIdentity == mapped.contentIdentity)
    let viewport = try RenderViewport(columns: 8, rows: 8)
    #expect(mapped.rayViewport(for: viewport) == raster)
    #expect(historicalBlended.rayViewport(for: viewport) == viewport)
    #expect(throws: RenderingContractError.invalidPresentationRayRaster) {
      try Self.mapped(rayRaster: raster, radius: 1)
    }
    #expect(throws: RenderingContractError.invalidPresentationHistoryMotion) {
      try Self.mapped(motionScale: 6)
    }
    for scale in [0, -1, Double.nan, Double.infinity] {
      #expect(throws: RenderingContractError.invalidPresentationHistoryMotion) {
        try Self.mapped(weight: 0.5, motionScale: scale)
      }
    }
  }

  @Test("a request marches the committed ray raster and is admitted on its pixel count")
  func rasterMappingRequest() throws {
    let fixture = try Fixture.make()
    let raster = try RenderViewport(columns: 4, rows: 2)
    // Eight ray pixels fit a budget of eight even though the presented
    // viewport holds sixty-four.
    let mapped = try Self.mapped(rayRaster: raster, maximumPixelCount: 8)
    let request = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: mapped,
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(request.rayRaster == raster)
    #expect(request.viewport == fixture.viewport)
    #expect(request.maximumAdmittedSamples == 8 * request.samplesPerRay)
    let unmapped = try RenderRequest(
      scene: fixture.scene,
      viewport: fixture.viewport,
      quality: Self.commitment(),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    #expect(unmapped.rayRaster == fixture.viewport)
    #expect(unmapped.contentIdentity != request.contentIdentity)
    #expect(throws: RenderingContractError.invalidPresentationRayRaster) {
      try RenderRequest(
        scene: fixture.scene,
        viewport: fixture.viewport,
        quality: Self.mapped(rayRaster: RenderViewport(columns: 16, rows: 2)),
        outputProfile: .displayPremultipliedRGBA8,
        outputIntent: .presentationOnly
      )
    }
    for quality in [mapped, try Self.mapped(retains: true)] {
      #expect(
        throws: RenderingContractError.presentationReconstructionRequiresPresentationOnly
      ) {
        try RenderRequest(
          scene: fixture.scene,
          viewport: fixture.viewport,
          quality: quality,
          outputProfile: .linearPremultipliedRGBA64,
          outputIntent: .offscreenReadback
        )
      }
    }
  }

  @Test("a higher rung never marches fewer rays than a lower one")
  func rasterMappingRungOrder() throws {
    let budget = try RenderPolicyDuration(nanoseconds: 1_000_000)
    func rung(
      _ raster: RenderViewport?, samples: UInt64, cubicBSpline: Bool = false,
      edgePreserving: Bool = false
    ) throws -> RenderQualityCommitment {
      try RenderQualityCommitment(
        sampleStepLength: 0.5,
        referenceSampleLength: 0.5,
        maximumPixelCount: 1_000,
        maximumSamplesPerRay: samples,
        maximumTotalSamples: 1_000 * samples,
        presentationReconstructionRadius: 0,
        presentationHistoryWeight: 0,
        presentationRayRaster: raster,
        presentationHistoryMotionScale: nil,
        retainsPresentationHistory: false,
        usesCubicBSplineReconstruction: cubicBSpline,
        usesEdgePreservingReconstruction: edgePreserving
      )
    }
    let small = try RenderViewport(columns: 8, rows: 4)
    let large = try RenderViewport(columns: 16, rows: 8)
    func configuration(_ rungs: [RenderQualityCommitment]) throws -> RenderPolicyConfiguration {
      try RenderPolicyConfiguration(
        qualityRungs: rungs,
        interactiveBudget: budget,
        settledBudget: budget,
        promotionEvidenceCount: 1,
        initialRungIndex: 0
      )
    }
    _ = try configuration([rung(small, samples: 10), rung(large, samples: 20)])
    _ = try configuration([rung(small, samples: 10), rung(nil, samples: 20)])
    _ = try configuration([
      rung(small, samples: 10, cubicBSpline: true), rung(large, samples: 20),
    ])
    _ = try configuration([
      rung(small, samples: 10, cubicBSpline: true, edgePreserving: true),
      rung(large, samples: 20, cubicBSpline: true),
    ])
    _ = try configuration([
      rung(small, samples: 10, cubicBSpline: true, edgePreserving: true),
      rung(large, samples: 20, cubicBSpline: true, edgePreserving: true),
    ])
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try configuration([
        rung(small, samples: 10, cubicBSpline: true),
        rung(large, samples: 20, cubicBSpline: true, edgePreserving: true),
      ])
    }
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try configuration([
        rung(small, samples: 10), rung(large, samples: 20, cubicBSpline: true),
      ])
    }
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try configuration([rung(large, samples: 10), rung(small, samples: 20)])
    }
    #expect(throws: RenderingContractError.invalidPolicyRungOrder(index: 1)) {
      try configuration([rung(nil, samples: 10), rung(large, samples: 20)])
    }
  }

  @Test("the staged fragment maps a smaller ray raster onto the presented raster and writes history on request")
  func rasterMappingWitness() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      Issue.record("A physical Metal device is required")
      return
    }
    let harness = try FragmentHarness(device: device)
    let rayColumns = 4
    let rayRows = 3
    let columns = 9
    let rows = 7
    // A constant raster reproduces exactly: the kernel partitions unity.
    let constant = [SIMD4<Float>](
      repeating: SIMD4(0.25, 0.5, 0.75, 1), count: rayColumns * rayRows
    )
    let constantOut = try harness.present(
      pixels: constant, columns: rayColumns, rows: rayRows, radius: 0,
      presentationColumns: columns, presentationRows: rows
    )
    #expect(constantOut.count == columns * rows)
    #expect(Self.maximumError(constantOut, [SIMD4<Float>](repeating: constant[0], count: columns * rows)) <= 1e-5)
    // A horizontal ramp is reproduced where every tap lies inside the raster
    // (columns 3...5 of the presented raster sample rays 1 to 2).
    var ramp = [SIMD4<Float>]()
    for _ in 0..<rayRows {
      for column in 0..<rayColumns {
        let value = Float(column) / Float(rayColumns - 1)
        ramp.append(SIMD4(value, value, value, 1))
      }
    }
    let rampOut = try harness.present(
      pixels: ramp, columns: rayColumns, rows: rayRows, radius: 0,
      presentationColumns: columns, presentationRows: rows
    )
    for column in 3...5 {
      let expected = Float(column) * Float(rayColumns - 1) / Float(columns - 1) / Float(rayColumns - 1)
      let observed = rampOut[column + 3 * columns].x
      #expect(abs(observed - expected) <= 1e-4)
    }
    // End rays sit on the end presented pixels: the mapped corner is the
    // clamped kernel of the corner ray (0.944 of ray 0 and 0.056 of ray 1).
    let corner = rampOut[0].x
    #expect(abs(corner - (1.0 / 18.0) * ramp[1].x) <= 1e-4)
    // History write without a weight (retention): the presented raster lands
    // in the history; without the flag the history is untouched.
    let history = try harness.makeSharedBuffer(
      [SIMD4<Float>](repeating: SIMD4(9, 9, 9, 9), count: columns * rows)
    )
    _ = try harness.present(
      pixels: ramp, columns: rayColumns, rows: rayRows, radius: 0,
      history: history, presentationColumns: columns, presentationRows: rows,
      historyWrite: false
    )
    #expect(harness.contents(of: history, count: columns * rows)[10].x == 9)
    let written = try harness.present(
      pixels: ramp, columns: rayColumns, rows: rayRows, radius: 0,
      history: history, presentationColumns: columns, presentationRows: rows,
      historyWrite: true
    )
    // The presented readback is half-rounded; the history keeps the float raster.
    #expect(Self.maximumError(harness.contents(of: history, count: columns * rows), written) <= 1e-3)
    // A blended frame at presented resolution mixes the history it wrote.
    let blended = try harness.present(
      pixels: constant, columns: rayColumns, rows: rayRows, radius: 0,
      historyWeight: 0.5, historyPresented: true, history: history,
      presentationColumns: columns, presentationRows: rows
    )
    var expected = [SIMD4<Float>]()
    for value in written { expected.append(0.5 * constant[0] + 0.5 * value) }
    #expect(Self.maximumError(blended, expected) <= 2e-3)
    // A one-to-one third row leaves the historical path byte-identical.
    let identity = try harness.present(
      pixels: ramp, columns: rayColumns, rows: rayRows, radius: 0
    )
    #expect(Self.maximumError(identity, ramp) <= 1e-3)
  }

  @Test("the motion displacement is the mean ray-raster shift of the volume corners")
  func motionDisplacement() throws {
    let fixture = try Fixture.make()
    let camera = fixture.scene.camera
    let shifted = try ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(
        x: camera.nearPlaneOrigin.x - 3,
        y: camera.nearPlaneOrigin.y + 4,
        z: camera.nearPlaneOrigin.z
      ),
      columnDirection: camera.columnDirection,
      rowDirection: camera.rowDirection,
      viewDirection: camera.viewDirection,
      columnSpacing: camera.columnSpacing,
      rowSpacing: camera.rowSpacing,
      depth: camera.depth
    )
    let displacement = try MetalVolumeExecutor.presentationMotionDisplacement(
      from: camera, to: shifted, geometry: fixture.scene.volume.geometry
    )
    #expect(abs(displacement - 5) <= 1e-9)
    let still = try MetalVolumeExecutor.presentationMotionDisplacement(
      from: camera, to: camera, geometry: fixture.scene.volume.geometry
    )
    #expect(still == 0)
    #expect(MetalVolumeExecutor.writesPresentationHistory(try Self.commitment(), directive: .blend) == false)
    #expect(MetalVolumeExecutor.writesPresentationHistory(try Self.commitment(), directive: .replace))
    #expect(MetalVolumeExecutor.writesPresentationHistory(try Self.mapped(retains: true), directive: .blend))
    #expect(MetalVolumeExecutor.writesPresentationHistory(try Self.commitment(historyWeight: 0.5), directive: .blend))
  }

  private static func mapped(
    rayRaster: RenderViewport? = nil,
    radius: Int = 0,
    weight: Double = 0,
    motionScale: Double? = nil,
    retains: Bool = false,
    maximumPixelCount: UInt64 = 64,
    cubicBSpline: Bool = false,
    edgePreserving: Bool = false
  ) throws -> RenderQualityCommitment {
    try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: maximumPixelCount,
      maximumSamplesPerRay: 64,
      maximumTotalSamples: 4_096,
      presentationReconstructionRadius: radius,
      presentationHistoryWeight: weight,
      presentationRayRaster: rayRaster,
      presentationHistoryMotionScale: motionScale,
      retainsPresentationHistory: retains,
      usesCubicBSplineReconstruction: cubicBSpline,
      usesEdgePreservingReconstruction: edgePreserving
    )
  }

  private static func opaque(_ domain: String, _ byte: UInt8) throws -> VoxeliaOpaqueIdentity {
    VoxeliaOpaqueIdentity(
      domain: try VoxeliaDigestDomain(domain),
      canonicalPayload: [byte]
    )
  }

  private static func pseudoRandomRaster(count: Int, seed: UInt32) -> [SIMD4<Float>] {
    var state = seed
    var pixels = [SIMD4<Float>]()
    pixels.reserveCapacity(count)
    for _ in 0..<count {
      var channels = [Float]()
      for _ in 0..<4 {
        state = state &* 1_664_525 &+ 1_013_904_223
        channels.append(Float(state >> 8) / Float(1 << 24))
      }
      pixels.append(SIMD4(channels[0], channels[1], channels[2], channels[3]))
    }
    return pixels
  }

  private static func commitment(
    radius: Int? = nil, historyWeight: Double? = nil
  ) throws -> RenderQualityCommitment {
    if let historyWeight {
      return try RenderQualityCommitment(
        sampleStepLength: 0.5,
        referenceSampleLength: 0.5,
        maximumPixelCount: 64,
        maximumSamplesPerRay: 64,
        maximumTotalSamples: 4_096,
        presentationReconstructionRadius: radius ?? 0,
        presentationHistoryWeight: historyWeight
      )
    }
    if let radius {
      return try RenderQualityCommitment(
        sampleStepLength: 0.5,
        referenceSampleLength: 0.5,
        maximumPixelCount: 64,
        maximumSamplesPerRay: 64,
        maximumTotalSamples: 4_096,
        presentationReconstructionRadius: radius
      )
    }
    return try RenderQualityCommitment(
      sampleStepLength: 0.5,
      referenceSampleLength: 0.5,
      maximumPixelCount: 64,
      maximumSamplesPerRay: 64,
      maximumTotalSamples: 4_096
    )
  }

  private static func boxAverage(
    _ pixels: [SIMD4<Float>], columns: Int, rows: Int, radius: Int
  ) -> [SIMD4<Float>] {
    var output = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: pixels.count)
    let neighbourCount = Float((2 * radius + 1) * (2 * radius + 1))
    for row in 0..<rows {
      for column in 0..<columns {
        var accumulated = SIMD4<Float>(repeating: 0)
        for rowOffset in -radius...radius {
          let sampleRow = min(max(row + rowOffset, 0), rows - 1)
          for columnOffset in -radius...radius {
            let sampleColumn = min(max(column + columnOffset, 0), columns - 1)
            accumulated += pixels[sampleColumn + sampleRow * columns]
          }
        }
        output[column + row * columns] = accumulated / neighbourCount
      }
    }
    return output
  }

  private static func maximumError(_ observed: [SIMD4<Float>], _ expected: [SIMD4<Float>]) -> Float {
    var maximum: Float = 0
    for index in observed.indices {
      for lane in 0..<4 {
        maximum = max(maximum, abs(observed[index][lane] - expected[index][lane]))
      }
    }
    return maximum
  }

  private static func mean(_ pixels: [SIMD4<Float>]) -> Float {
    var total: Float = 0
    for pixel in pixels { total += pixel.x + pixel.y + pixel.z + pixel.w }
    return total / Float(pixels.count * 4)
  }

  /// Mean absolute deviation of every channel from the raster mean.
  private static func spread(_ pixels: [SIMD4<Float>]) -> Float {
    let average = mean(pixels)
    var total: Float = 0
    for pixel in pixels {
      total += abs(pixel.x - average) + abs(pixel.y - average)
        + abs(pixel.z - average) + abs(pixel.w - average)
    }
    return total / Float(pixels.count * 4)
  }

  private struct Fixture {
    let scene: RenderScene
    let viewport: RenderViewport

    static func make() throws -> Fixture {
      let values = (0..<(8 * 8 * 8)).map { UInt8(truncatingIfNeeded: $0) }
      let volume = try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
      let scene = try RenderScene(
        volume: volume,
        camera: ParallelRenderCamera(
          nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
          columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
          rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
          viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
          columnSpacing: 1,
          rowSpacing: 1,
          depth: 8
        ),
        transferFunction: RenderTransferFunction(controlPoints: [
          RenderTransferControlPoint(
            scalar: 0,
            value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
          ),
          RenderTransferControlPoint(
            scalar: 255,
            value: RenderLinearRGBA(red: 0.8, green: 0.4, blue: 0.2, opacity: 0.9)
          ),
        ]),
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      )
      return Fixture(scene: scene, viewport: try RenderViewport(columns: 8, rows: 8))
    }
  }

  /// Drives the staged presentation vertex and fragment entry points into an
  /// offscreen float raster so the reconstruction can be read back exactly.
  private struct FragmentHarness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    init(device: any MTLDevice) throws {
      self.device = device
      let artifact = try MetalShaderAuthority.stagedArtifact()
      let data = unsafe artifact.bytes.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
      let library = try device.makeLibrary(data: data)
      guard
        let vertex = library.makeFunction(
          name: MetalShaderAuthority.presentationVertexEntryPoint
        ),
        let fragment = library.makeFunction(
          name: MetalShaderAuthority.presentationFragmentEntryPoint
        ),
        let queue = device.makeCommandQueue()
      else {
        throw MetalContractError.presentationPipelineUnavailable
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertex
      descriptor.fragmentFunction = fragment
      descriptor.colorAttachments[0].pixelFormat = .rgba32Float
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
      self.queue = queue
    }

    func present(
      pixels: [SIMD4<Float>], columns: Int, rows: Int, radius: UInt32,
      historyWeight: Float = 0, historyPresented: Bool = false,
      history: (any MTLBuffer)? = nil,
      presentationColumns: Int? = nil, presentationRows: Int? = nil,
      historyWrite: Bool? = nil
    ) throws -> [SIMD4<Float>] {
      let rayColumns = columns
      let rayRows = rows
      let columns = presentationColumns ?? rayColumns
      let rows = presentationRows ?? rayRows
      // Third count row as the executor packs it: the presented raster and
      // whether the frame writes the history (a blended frame does).
      let counts = [
        SIMD4<UInt32>(0, 0, 0, 0),
        SIMD4<UInt32>(UInt32(rayColumns), UInt32(rayRows), 1, radius),
        SIMD4<UInt32>(
          UInt32(columns), UInt32(rows),
          (historyWrite ?? (historyWeight > 0)) ? 1 : 0, 0
        ),
      ]
      var vectors = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: 10)
      vectors[9] = SIMD4(0, 1, historyWeight, historyPresented ? 1 : 0)
      let pixelBuffer = try makeBuffer(pixels)
      let countBuffer = try makeBuffer(counts)
      let vectorBuffer = try makeBuffer(vectors)
      let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba32Float, width: columns, height: rows, mipmapped: false
      )
      textureDescriptor.usage = [.renderTarget]
      textureDescriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
        throw MetalContractError.resourceAllocationFailed
      }
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = texture
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .store
      guard let commandBuffer = queue.makeCommandBuffer(),
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
      else {
        throw MetalContractError.presentationCommandEncodingFailed
      }
      encoder.setRenderPipelineState(pipeline)
      encoder.setFragmentBuffer(pixelBuffer, offset: 0, index: 0)
      encoder.setFragmentBuffer(countBuffer, offset: 0, index: 1)
      encoder.setFragmentBuffer(vectorBuffer, offset: 0, index: 2)
      encoder.setFragmentBuffer(history ?? pixelBuffer, offset: 0, index: 3)
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      encoder.endEncoding()
      commandBuffer.commit()
      commandBuffer.waitUntilCompleted()
      guard commandBuffer.status == .completed else {
        throw MetalContractError.commandExecutionFailed
      }
      var output = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: columns * rows)
      let bytesPerRow = columns * MemoryLayout<SIMD4<Float>>.stride
      unsafe output.withUnsafeMutableBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe texture.getBytes(
          base,
          bytesPerRow: bytesPerRow,
          from: MTLRegionMake2D(0, 0, columns, rows),
          mipmapLevel: 0
        )
      }
      return output
    }

    func makeSharedBuffer(_ values: [SIMD4<Float>]) throws -> any MTLBuffer {
      try makeBuffer(values)
    }

    func contents(of buffer: any MTLBuffer, count: Int) -> [SIMD4<Float>] {
      var output = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: count)
      unsafe output.withUnsafeMutableBytes { bytes in
        guard let base = bytes.baseAddress else { return }
        unsafe base.copyMemory(from: buffer.contents(), byteCount: bytes.count)
      }
      return output
    }

    private func makeBuffer<Element>(_ values: [Element]) throws -> any MTLBuffer {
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
