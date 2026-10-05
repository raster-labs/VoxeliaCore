// SPDX-License-Identifier: MIT
import Testing
@unsafe @preconcurrency import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Bounded two-operation source and frame lifetime", .serialized)
struct RenderPresentationPipelineLifetimeTests {
    private func opaque(_ name: String) throws -> VoxeliaOpaqueIdentity {
        try .init(domain: .init("voxelia.tests.pipeline-lifetime.\(name).v1"), canonicalPayload: [1])
    }

    @Test("cancel and close join both actual-positive operations without releasing their source early")
    @MainActor
    func cancelAndCloseBoth() async throws {
        let source = try PH03Fixture.volume(dimensions: (2, 2, 1), values: [0, 80, 160, 255])
        let field = try ScalarImageField(sourceVolume: source)
        let mask = try BinaryVoxelMask(packedBits: .init(copying: [0b0000_1010], budget: .init(maximumBytes: 1)),
            geometry: source.geometry, sourceIdentity: source.sourceIdentity)
        let maskData = try RenderVolumeMaskData(masks: [mask], maximumMaskCount: 1, maximumPackedBytes: 1)
        let selection = try RenderVolumeMasking(data: maskData, visibilityMaskIndex: nil, visibleOutsideMask: false,
            appearances: [.init(maskIndex: 0, value: .init(red: 1, green: 0, blue: 0, opacity: 0.5))],
            maximumAppearanceCount: 1)
        let viewport = try RenderViewport(columns: 4, rows: 4)
        let request = try ScalarPlaneRenderRequest(sampling: .init(field: field,
            grid: .init(frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
                columns: 4, rows: 4, columnSpacing: 0.25, rowSpacing: 0.25),
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .nearest,
            values: .stored, reduction: .mean),
            displayMapping: .window(.init(centre: 127.5, width: 255, function: .linearExact)),
            mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
            background: .init(red: 0, green: 0, blue: 0, opacity: 1),
            outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly,
            masking: .init(selection: selection, depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
                reduction: .any)).rasterRequest
        let context = try await MetalRenderContext(residencyIdentity: .init(opaqueIdentity: opaque("residency")),
            ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
            resourceBudget: .init(maximumResidentBytes: 4 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(),
            surfaceIdentity: .init(opaqueIdentity: opaque("surface")), viewport: viewport,
            maximumInFlightPresentations: 2, minimumPresentationDuration: .init(nanoseconds: 16_666_667))
        let session = try context.makeSession(target: target, sessionIdentity: .init(opaqueIdentity: opaque("session")),
            presentationAuthorityIdentity: .init(opaqueIdentity: opaque("authority")),
            policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
                maximumPixelCount: 16, maximumSamplesPerRay: 4, maximumTotalSamples: 64)],
                interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
                promotionEvidenceCount: 2, initialRungIndex: 0))
        let resident = try await context.publishScalarFieldFloat32(field, values: .stored)
        let residentMask = try await context.publishMaskData(maskData)
        let first = Task { @MainActor in try await session.submit(raster: request, residentField: resident, maximumSampleCount: 64, residentMaskData: residentMask) }
        for _ in 0..<500 {
            if await session.snapshot().presentation.committedGeneration != nil { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        let second = Task { @MainActor in try await session.submit(raster: request, residentField: resident, maximumSampleCount: 64, residentMaskData: residentMask) }
        for _ in 0..<500 {
            if target.outstandingPresentationCount == 2 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        let pending = await session.snapshot()
        #expect(target.outstandingPresentationCount == 2)
        #expect(pending.inFlightOperationCount == 2)
        #expect(pending.residency.activeUseCount == 4)
        #expect(pending.residency.livePhysicalAllocationCount == 2)
        #expect(pending.resources.activeReservationCount == 4)
        #expect(pending.presentation.recordedTotal == 0)
        #expect(throws: MetalContractError.presentationTargetBusy) { try target.resize(to: viewport) }
        first.cancel(); second.cancel()
        let close = Task { @MainActor in try await session.closeAndDrain() }
        await #expect(throws: (any Error).self) { try await first.value }
        await #expect(throws: (any Error).self) { try await second.value }
        let closed = try await close.value
        #expect(closed.state == .closed && closed.inFlightOperationCount == 0)
        #expect(closed.presentedFrameTotal == 0 && closed.failedSubmittedFrameTotal == 2)
        #expect(closed.presentation.committedGeneration == nil && closed.presentation.recordedTotal == 0)
        #expect(closed.residency.activeUseCount == 0 && closed.resources.activeReservationCount == 2)
        #expect(target.outstandingPresentationCount == 0)
        let ended = try await context.closeAndDrain()
        #expect(ended.resources.activeReservationCount == 0 && ended.resources.residentBytes == 0)
        #expect(ended.resources.cumulativeReservedBytes == ended.resources.cumulativeReleasedBytes)
        #expect(ended.residency.livePhysicalAllocationCount == 0 && !ended.residency.physicalAllocationAccountingViolation)
        #expect(ended.presentationObservers.activeCount == 0)
    }
}
