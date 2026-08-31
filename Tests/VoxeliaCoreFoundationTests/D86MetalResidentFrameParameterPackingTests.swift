// SPDX-License-Identifier: MIT

import Testing
@unsafe @preconcurrency import Metal
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial

@testable import VoxeliaMetal

@Suite("D86 Metal resident-frame parameter packing", .serialized)
struct D86MetalResidentFrameParameterPackingTests {
  private func volume() throws -> NativeScalarVolume {
    let values = (0..<(8 * 8 * 8)).map { UInt8(truncatingIfNeeded: $0) }
    return try PH03Fixture.volume(dimensions: (8, 8, 8), values: values)
  }

  private func scene(volume: NativeScalarVolume) throws
    -> RenderScene
  {
    try RenderScene(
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
  }

  @unsafe
  private func values<Element>(
    from buffer: any MTLBuffer,
    offset: Int,
    count: Int,
    as _: Element.Type
  ) -> [Element] {
    let pointer = unsafe buffer.contents().advanced(by: offset).bindMemory(
      to: Element.self,
      capacity: count
    )
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: count))
  }

  @Test("standard resident parameters share one aligned allocation")
  func standardLayout() throws {
    let layout = try MetalVolumeExecutor.residentPresentationParameterLayout(
      controlRowCount: 4,
      vectorRowCount: 9,
      countRowCount: 2
    )

    #expect(layout.controlRowsOffset == 0)
    #expect(layout.vectorsOffset == 256)
    #expect(layout.countsOffset == 512)
    #expect(layout.byteCount == 544)
  }

  @Test("larger transfer functions preserve non-overlapping aligned regions")
  func expandedLayout() throws {
    let layout = try MetalVolumeExecutor.residentPresentationParameterLayout(
      controlRowCount: 33,
      vectorRowCount: 9,
      countRowCount: 2
    )

    #expect(layout.controlRowsOffset == 0)
    #expect(layout.vectorsOffset == 768)
    #expect(layout.countsOffset == 1_024)
    #expect(layout.byteCount == 1_056)
    #expect(layout.vectorsOffset.isMultiple(of: 256))
    #expect(layout.countsOffset.isMultiple(of: 256))
  }

#if !DEBUG
  @Test(
    "packed Metal bytes preserve all three typed parameter regions",
    .disabled(
      "Superseded by D87 four-buffer Release-correctness rollback under optimized builds"
    )
  )
#else
  @Test("packed Metal bytes preserve all three typed parameter regions")
#endif
  func exactPackedBufferContents() throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    var controlRows = [SIMD4<Float>]()
    for index in 0..<4 {
      let value = Float(index)
      controlRows.append(SIMD4(value, value + 1, value + 2, value + 3))
    }
    var vectors = [SIMD4<Float>]()
    for index in 0..<9 {
      let value = Float(index)
      vectors.append(SIMD4(value + 10, value + 20, value + 30, value + 40))
    }
    let counts = [
      SIMD4<UInt32>(8, 9, 10, 2),
      SIMD4<UInt32>(32, 24, 16, 0),
    ]
    let layout = try MetalVolumeExecutor.residentPresentationParameterLayout(
      controlRowCount: controlRows.count,
      vectorRowCount: vectors.count,
      countRowCount: counts.count
    )
    guard let buffer = device.makeBuffer(
      length: layout.byteCount,
      options: .storageModeShared
    ) else {
      throw MetalContractError.resourceAllocationFailed
    }

    try unsafe MetalVolumeExecutor.copyResidentPresentationParameters(
      controlRows: controlRows,
      vectors: vectors,
      counts: counts,
      to: buffer,
      layout: layout
    )

    #expect(
      unsafe values(
        from: buffer,
        offset: layout.controlRowsOffset,
        count: controlRows.count,
        as: SIMD4<Float>.self
      ) == controlRows
    )
    #expect(
      unsafe values(
        from: buffer,
        offset: layout.vectorsOffset,
        count: vectors.count,
        as: SIMD4<Float>.self
      ) == vectors
    )
    #expect(
      unsafe values(
        from: buffer,
        offset: layout.countsOffset,
        count: counts.count,
        as: SIMD4<UInt32>.self
      ) == counts
    )
  }

  @Test("empty parameter regions refuse before allocation")
  func emptyRegionRefusal() {
    #expect(throws: MetalContractError.resourceSizeOverflow) {
      try MetalVolumeExecutor.residentPresentationParameterLayout(
        controlRowCount: 0,
        vectorRowCount: 9,
        countRowCount: 2
      )
    }
  }

  @Test("overflowing parameter regions refuse before allocation")
  func overflowRefusal() {
    #expect(throws: MetalContractError.resourceSizeOverflow) {
      try MetalVolumeExecutor.residentPresentationParameterLayout(
        controlRowCount: Int.max,
        vectorRowCount: 9,
        countRowCount: 2
      )
    }
  }

  @Test(
    "resident preflight independently models exactly two allocations",
    .disabled("Superseded by D87 four-buffer Release-correctness rollback")
  )
  func exactTwoAllocationModel() async throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    let viewport = try RenderViewport(columns: 32, rows: 32)
    let request = try RenderRequest(
      scene: scene(volume: volume()),
      viewport: viewport,
      quality: RenderQualityCommitment(
        sampleStepLength: 1,
        referenceSampleLength: 1,
        maximumPixelCount: 4_096,
        maximumSamplesPerRay: 16,
        maximumTotalSamples: 65_536
      ),
      outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
    let granularity: UInt64 = 16 * 1_024
    let layout = try MetalVolumeExecutor.residentPresentationParameterLayout(
      controlRowCount: request.scene.transferFunction.controlPoints.count * 2,
      vectorRowCount: 9,
      countRowCount: 2
    )
    let parameterModel = device.heapBufferSizeAndAlign(
      length: layout.byteCount,
      options: .storageModeShared
    )
    let outputModel = device.heapBufferSizeAndAlign(
      length: viewport.pixelCount * MemoryLayout<SIMD4<Float>>.stride,
      options: .storageModePrivate
    )
    let parameterBytes = try #require(UInt64(exactly: parameterModel.size))
    let outputBytes = try #require(UInt64(exactly: outputModel.size))
    let expected = try MetalVolumeExecutor.roundedAllocationBytes(
      parameterBytes,
      granularity: granularity
    ) + MetalVolumeExecutor.roundedAllocationBytes(
      outputBytes,
      granularity: granularity
    )
    let executor = try MetalVolumeExecutor()
    let actual = try await executor.modeledResidentPresentationRequestedBytes(
      request: request,
      perAllocationGranularityBytes: granularity
    )

    #expect(actual == expected)
  }

  @Test(
    "physical Metal topology owns and releases exactly two buffer objects",
    .disabled("Superseded by D87 four-buffer Release-correctness rollback")
  )
  func physicalTwoBufferAllocation() async throws {
    let layout = try MetalVolumeExecutor.residentPresentationParameterLayout(
      controlRowCount: 4,
      vectorRowCount: 9,
      countRowCount: 2
    )
    let executor = try MetalVolumeExecutor()
    let witness = try await unsafe executor.residentPresentationTransientAllocationWitness(
      parameterByteCount: layout.byteCount,
      outputByteCount: 32 * 32 * MemoryLayout<SIMD4<Float>>.stride
    )

    #expect(witness.actualAllocatedBytes > 0)
    #expect(witness.liveAllocationCount == 2)
    #expect(witness.highWaterAllocationCount == 2)
    #expect(witness.lifetimeAllocationCount == 2)
    #expect(witness.releasedLiveAllocationCount == 0)
    #expect(witness.lifetimeReleaseCount == 2)
    #expect(!witness.hasAccountingViolation)
  }
}
