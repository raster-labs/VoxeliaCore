// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaGeometry
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH08 Metal device execution", .serialized)
struct PH08MetalDeviceTests {
  private struct Fixture {
    let request: RenderRequest
    let reference: ReferenceImage
  }

  @Test("the staged shader is the pinned precompiled artifact")
  func pinnedShaderArtifact() throws {
    let artifact = try MetalShaderAuthority.stagedArtifact()
    #expect(artifact.manifest.schemaVersion == "1.0.0")
    #expect(artifact.manifest.sourceSha256 == MetalShaderAuthority.sourceSha256)
    #expect(artifact.manifest.entryPoints == MetalShaderAuthority.requiredEntryPoints)
    #expect(!artifact.bytes.isEmpty)
    #if os(macOS)
      #expect(artifact.manifest.target == "air64-apple-macos15.0")
    #endif
  }

  @Test("packaged applications resolve the staged resource without developer fallback")
  func packagedShaderResourceResolution() throws {
    let temporaryRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let resourceRoot = temporaryRoot.appendingPathComponent("Resources", isDirectory: true)
    let packagedMetal = resourceRoot
      .appendingPathComponent(MetalShaderAuthority.swiftPMResourceBundleName, isDirectory: true)
      .appendingPathComponent("Metal", isDirectory: true)
    try FileManager.default.createDirectory(
      at: packagedMetal,
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }

    var developerFallbackEvaluated = false
    let resolved = MetalShaderAuthority.artifactResourceDirectoryURL(
      applicationResourceURL: resourceRoot,
      isPackagedApplication: true,
      developerResourceDirectory: {
        developerFallbackEvaluated = true
        return nil
      }
    )

    #expect(resolved == packagedMetal)
    #expect(!developerFallbackEvaluated)
  }

  @Test("missing packaged resource refuses without evaluating Bundle.module")
  func missingPackagedShaderResourceRefusal() {
    var developerFallbackEvaluated = false
    let resolved = MetalShaderAuthority.artifactResourceDirectoryURL(
      applicationResourceURL: FileManager.default.temporaryDirectory,
      isPackagedApplication: true,
      developerResourceDirectory: {
        developerFallbackEvaluated = true
        return nil
      }
    )

    #expect(resolved == nil)
    #expect(!developerFallbackEvaluated)
  }

  @Test("Metal refusal identities are exhaustive and stable")
  func refusalRegistry() {
    let errors: [MetalContractError] = [
      .deviceUnavailable,
      .commandQueueUnavailable,
      .shaderArtifactMissing,
      .shaderManifestInvalid,
      .shaderArtifactDigestMismatch,
      .shaderEntryPointMissing,
      .unsupportedVolumeDimensions,
      .unsupportedOutputProfile,
      .unsupportedOutputIntent,
      .resourceSizeOverflow,
      .resourceAllocationFailed,
      .commandEncodingFailed,
      .commandExecutionFailed,
      .gpuTimingUnavailable,
      .readbackValueInvalid,
      .presentationPipelineUnavailable,
      .presentationTargetInactive,
      .presentationTargetBusy,
      .presentationTargetDescriptorMismatch,
      .presentationDeviceMismatch,
      .drawableUnavailable,
      .drawableIdentifierOverflow,
      .drawableTextureMismatch,
      .drawableLeaseMismatch,
      .presentationCommandEncodingFailed,
      .presentedTimeUnavailable,
      .presentationTimeout,
      .residentVolumeForeignHandle,
      .residentVolumeEvicted,
      .residentVolumeMissing,
      .residentVolumeDuplicate,
      .residentVolumeBudgetExceeded,
      .residentVolumeDeviceMismatch,
      .residentVolumeSessionClosed,
      .residentVolumeContentMismatch,
      .residentVolumeAccountingMismatch,
      .deviceScalarConversionNotFinite,
      .presentationHistoryUnavailable,
      .presentationMappingRequiresResidency,
      .residentBlockRangeLayoutOverflow,
      .residentGradientFieldMismatch,
      .deviceScalarConversionInexact,
      .renderContextDuplicateSession,
      .renderContextSessionLimit,
      .renderContextOwnsSources,
      .deviceRegionNotRepresentable,
      .deviceClippingNotRepresentable,
      .deviceMaskingNotRepresentable,
    ]
    #expect(MetalRefusalRegistry.all.count == errors.count)
    #expect(Set(MetalRefusalRegistry.all.map(\.code)).count == errors.count)
    #expect(errors.map(MetalRefusalRegistry.identity).map(\.code) == [
      "VOX-MTL-001", "VOX-MTL-002", "VOX-MTL-003", "VOX-MTL-004", "VOX-MTL-005",
      "VOX-MTL-006", "VOX-MTL-007", "VOX-MTL-008", "VOX-MTL-009", "VOX-MTL-010",
      "VOX-MTL-011", "VOX-MTL-012", "VOX-MTL-013", "VOX-MTL-014", "VOX-MTL-015",
      "VOX-MTL-016", "VOX-MTL-017", "VOX-MTL-018", "VOX-MTL-019", "VOX-MTL-020",
      "VOX-MTL-021", "VOX-MTL-022", "VOX-MTL-023", "VOX-MTL-024", "VOX-MTL-025",
      "VOX-MTL-026", "VOX-MTL-027",
      "VOX-MTL-028", "VOX-MTL-029", "VOX-MTL-030", "VOX-MTL-031", "VOX-MTL-032",
      "VOX-MTL-033", "VOX-MTL-034", "VOX-MTL-035", "VOX-MTL-036",
      "VOX-MTL-037", "VOX-MTL-038", "VOX-MTL-039", "VOX-MTL-040", "VOX-MTL-041", "VOX-MTL-042", "VOX-MTL-043", "VOX-MTL-044", "VOX-MTL-045", "VOX-MTL-046", "VOX-MTL-047", "VOX-MTL-048",
    ])
  }

  @Test("actual Metal output matches the independent CPU oracle")
  func cpuEquivalence() async throws {
    let fixture = try makeFixture()
    let ledger = try makeLedger()
    let executor = try MetalVolumeExecutor()
    let observation = try await executor.execute(
      request: fixture.request,
      ledger: ledger,
      reservationIdentity: try reservation(1)
    )
    let observed = try components(from: observation.result)
    let expected = fixture.reference.pixels.flatMap {
      [$0.red, $0.green, $0.blue, $0.opacity]
    }
    #expect(observed.count == expected.count)
    let differences = zip(observed, expected).enumerated().map {
      (index: $0.offset, observed: $0.element.0, expected: $0.element.1,
       error: abs($0.element.0 - $0.element.1))
    }
    let worst = differences.max { $0.error < $1.error }
    let maximumError = worst?.error ?? .infinity
    #expect(
      maximumError <= 0.000_01,
      "maximum component error: \(maximumError), index: \(worst?.index ?? -1), observed: \(worst?.observed ?? .nan), expected: \(worst?.expected ?? .nan)"
    )
    #expect(observation.gpuExecutionDuration.nanoseconds > 0)
    #expect(observation.cpuEncodingDuration.nanoseconds > 0)
    #expect(observation.accountedResourceBytes >= observation.actualAllocatedBytes)
    let snapshot = await ledger.snapshot()
    #expect(snapshot.activeReservationCount == 0)
    #expect(snapshot.residentBytes == 0)
  }

  @Test("one hundred device executions release every resource reservation")
  func deviceResourceSoak() async throws {
    let fixture = try makeFixture()
    let ledger = try makeLedger()
    let executor = try MetalVolumeExecutor()
    for cycle in 0..<100 {
      let observation = try await executor.execute(
        request: fixture.request,
        ledger: ledger,
        reservationIdentity: try reservation(UInt8(truncatingIfNeeded: cycle))
      )
      #expect(observation.accountedResourceBytes >= observation.actualAllocatedBytes)
      let snapshot = await ledger.snapshot()
      #expect(snapshot.activeReservationCount == 0)
      #expect(snapshot.residentBytes == 0)
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.lifetimeReservationCount == 100)
    #expect(snapshot.cumulativeReservedBytes == snapshot.cumulativeReleasedBytes)
  }

  @Test("device padding exclusion matches the coverage-aware CPU oracle")
  func storedValueExclusionCPUEquivalence() async throws {
    let fixture = try makeFixture(
      constantOpacity: 1,
      storedValueExclusion: ScalarStoredValueExclusion(
        inclusiveLowerBound: 0,
        upperBound: 0
      )
    )
    let ledger = try makeLedger()
    let observation = try await MetalVolumeExecutor().execute(
      request: fixture.request,
      ledger: ledger,
      reservationIdentity: try reservation(205)
    )
    let observed = try components(from: observation.result)
    let expected = fixture.reference.pixels.flatMap {
      [$0.red, $0.green, $0.blue, $0.opacity]
    }
    let allObservedComponentsAreFinite = observed.allSatisfy { $0.isFinite }
    #expect(allObservedComponentsAreFinite)
    #expect(observed.count == expected.count)
    let maximumError = zip(observed, expected)
      .map { abs($0.0 - $0.1) }
      .max() ?? .infinity
    #expect(maximumError <= 0.000_01, "maximum component error: \(maximumError)")
    let snapshot = await ledger.snapshot()
    #expect(snapshot.activeReservationCount == 0)
    #expect(snapshot.residentBytes == 0)
  }

  @Test("unsupported Metal requests refuse without allocation or fallback")
  func unsupportedRequests() async throws {
    let ledger = try makeLedger()
    let executor = try MetalVolumeExecutor()
    let displayRequest = try makeFixture(
      outputProfile: .displayPremultipliedRGBA8
    ).request
    await #expect(throws: MetalContractError.unsupportedOutputProfile) {
      try await executor.execute(
        request: displayRequest,
        ledger: ledger,
        reservationIdentity: try reservation(201)
      )
    }
    let presentationRequest = try makeFixture(
      outputIntent: .presentationOnly
    ).request
    await #expect(throws: MetalContractError.unsupportedOutputIntent) {
      try await executor.execute(
        request: presentationRequest,
        ledger: ledger,
        reservationIdentity: try reservation(202)
      )
    }
    let oneVoxelRequest = try makeFixture(size: 1).request
    await #expect(throws: MetalContractError.unsupportedVolumeDimensions) {
      try await executor.execute(
        request: oneVoxelRequest,
        ledger: ledger,
        reservationIdentity: try reservation(203)
      )
    }
    let snapshot = await ledger.snapshot()
    #expect(snapshot.lifetimeReservationCount == 0)
    #expect(snapshot.residentBytes == 0)
  }

  @Test("presentation-with-readback remains bound to the exact request")
  func presentationReadbackBinding() async throws {
    let fixture = try makeFixture(outputIntent: .presentationAndReadback)
    let ledger = try makeLedger()
    let observation = try await MetalVolumeExecutor().execute(
      request: fixture.request,
      ledger: ledger,
      reservationIdentity: try reservation(204)
    )
    guard case .presentationAndReadback = observation.result.output else {
      Issue.record("Metal execution must retain presentation-with-readback intent")
      return
    }
    #expect(observation.result.requestIdentity == fixture.request.contentIdentity)
    #expect(try components(from: observation.result).count == fixture.reference.pixels.count * 4)
  }

  private func makeFixture(
    size: Int = 8,
    outputProfile: RenderOutputProfile = .linearPremultipliedRGBA64,
    outputIntent: RenderOutputIntent = .offscreenReadback,
    constantOpacity: Double? = nil,
    storedValueExclusion: ScalarStoredValueExclusion = .none
  ) throws -> Fixture {
    var values = [UInt8]()
    values.reserveCapacity(size * size * size)
    for z in 0..<size {
      for y in 0..<size {
        for x in 0..<size {
          let dx = Double(x) - 3.5
          let dy = Double(y) - 3.5
          let dz = Double(z) - 3.5
          let radius = (dx * dx + dy * dy + dz * dz).squareRoot()
          values.append(UInt8(max(0, min(255, Int((255 - radius * 42).rounded())))))
        }
      }
    }
    let volume = try PH03Fixture.volume(
      dimensions: (size, size, size),
      values: values,
      storedValueExclusion: storedValueExclusion
    )
    let camera = try ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
      columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
      rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
      viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
      columnSpacing: 1,
      rowSpacing: 1,
      depth: Double(size)
    )
    let renderTransfer = try RenderTransferFunction(controlPoints: [
      RenderTransferControlPoint(
        scalar: 0,
        value: RenderLinearRGBA(
          red: 0,
          green: 0,
          blue: 0,
          opacity: constantOpacity ?? 0
        )
      ),
      RenderTransferControlPoint(
        scalar: 96,
        value: RenderLinearRGBA(
          red: 0.15,
          green: 0.35,
          blue: 0.8,
          opacity: constantOpacity ?? 0.12
        )
      ),
      RenderTransferControlPoint(
        scalar: 255,
        value: RenderLinearRGBA(
          red: 0.9,
          green: 0.45,
          blue: 0.1,
          opacity: constantOpacity ?? 0.9
        )
      ),
    ])
    let viewport = try RenderViewport(columns: size, rows: size)
    let request = try RenderRequest(
      scene: RenderScene(
        volume: volume,
        camera: camera,
        transferFunction: renderTransfer,
        background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
      ),
      viewport: viewport,
      quality: RenderQualityCommitment(
        sampleStepLength: 0.5,
        referenceSampleLength: 1,
        maximumPixelCount: UInt64(viewport.pixelCount),
        maximumSamplesPerRay: UInt64(size * 2),
        maximumTotalSamples: UInt64(viewport.pixelCount * size * 2)
      ),
      outputProfile: outputProfile,
      outputIntent: outputIntent
    )
    let referenceTransfer = try ReferenceTransferFunction(controlPoints: [
      ReferenceTransferControlPoint(
        scalar: 0,
        value: ReferenceRGBA(
          red: 0,
          green: 0,
          blue: 0,
          opacity: constantOpacity ?? 0
        )
      ),
      ReferenceTransferControlPoint(
        scalar: 96,
        value: ReferenceRGBA(
          red: 0.15,
          green: 0.35,
          blue: 0.8,
          opacity: constantOpacity ?? 0.12
        )
      ),
      ReferenceTransferControlPoint(
        scalar: 255,
        value: ReferenceRGBA(
          red: 0.9,
          green: 0.45,
          blue: 0.1,
          opacity: constantOpacity ?? 0.9
        )
      ),
    ])
    var rays = [FiniteRaySegment3D]()
    rays.reserveCapacity(viewport.pixelCount)
    for row in 0..<viewport.rows {
      for column in 0..<viewport.columns {
        rays.append(try camera.ray(column: column, row: row, viewport: viewport))
      }
    }
    let reference = try ReferenceVolumeRenderer.render(
      volume: volume,
      rays: ParallelRayBundle(rays: rays),
      columns: viewport.columns,
      rows: viewport.rows,
      transferFunction: referenceTransfer,
      plan: ReferenceMarchPlan(stepLength: 0.5, referenceLength: 1)
    )
    return Fixture(request: request, reference: reference)
  }

  private func makeLedger() throws -> BoundedResourceLedger {
    BoundedResourceLedger(
      ledgerIdentity: try ResourceLedgerIdentity(
        opaqueIdentity: VoxeliaOpaqueIdentity(
          domain: VoxeliaDigestDomain("voxelia.tests.ph08.metal-ledger.v1"),
          canonicalPayload: [1]
        )
      ),
      budget: try ResourceBudget(
        maximumResidentBytes: 16 * 1_024 * 1_024,
        allocationGranularityBytes: 16 * 1_024
      )
    )
  }

  private func reservation(_ value: UInt8) throws -> ResourceReservationIdentity {
    try ResourceReservationIdentity(
      opaqueIdentity: VoxeliaOpaqueIdentity(
        domain: VoxeliaDigestDomain("voxelia.tests.ph08.metal-reservation.v1"),
        canonicalPayload: [value]
      )
    )
  }

  private func components(from result: RenderResult) throws -> [Double] {
    let readback: RenderReadback
    switch result.output {
    case .offscreenReadback(let value), .presentationAndReadback(let value):
      readback = value
    case .presentationCompleted:
      Issue.record("Metal execution must return its requested readback")
      return []
    }
    var result = [Double]()
    result.reserveCapacity(readback.storage.count / 8)
    for offset in stride(from: 0, to: readback.storage.count, by: 8) {
      var bits: UInt64 = 0
      for index in 0..<8 {
        bits |= UInt64(try readback.storage.byte(at: offset + index)) << UInt64(index * 8)
      }
      result.append(Double(bitPattern: bits))
    }
    return result
  }
}
