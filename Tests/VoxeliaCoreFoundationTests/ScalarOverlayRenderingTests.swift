// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif
import Testing
import QuartzCore
import VoxeliaCore
import VoxeliaCPU
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaStorage
import VoxeliaSpatial
@testable import VoxeliaMetal

struct ScalarOverlayRenderingTests {
    @Test("Metal continuous overlays match CPU order, zero/unknown coverage and binary visibility")
    func metalParity() async throws {
        let executor = try MetalVolumeExecutor()
        let identity = VoxeliaOpaqueIdentity(domain: try .init("voxelia.tests.scalar-overlay-parity.v1"), canonicalPayload: [1])
        let ledger = BoundedResourceLedger(ledgerIdentity: try .init(opaqueIdentity: identity),
            budget: try .init(maximumResidentBytes: 1_048_576, allocationGranularityBytes: 16384))
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let excluded = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1],
            storedValueExclusion: .init(inclusiveLowerBound: 1, upperBound: 1))
        let red = try layer(), blue = try layer(blue: true), partial = try layer(bits: 3)
        let forward = try RenderScalarPlaneOverlays(layers: [red, blue], maximumLayers: 2, maximumRetainedBytes: 8)
        let reverse = try RenderScalarPlaneOverlays(layers: [blue, red], maximumLayers: 2, maximumRetainedBytes: 8)
        let unknown = try RenderScalarPlaneOverlays(layers: [partial], maximumLayers: 1, maximumRetainedBytes: 4)
        let complete = try RenderScalarPlaneOverlays(layers: [layer(bits: nil)], maximumLayers: 1, maximumRetainedBytes: 3)
        let completeUpload = try MetalScalarOverlaySource(complete, maximumByteCount: 12)
        #expect(completeUpload.byteCount == 12 && completeUpload.entries[0].assessment == nil)
        #expect(completeUpload.entries[0].assessmentByteOffset == Int(UInt32.max))
        let hidden = try PlaneMaskReferenceTests().selection(source, bits: [0], visible: 0)
        var requests = try [request(source, overlays: forward), request(source, overlays: reverse),
            request(source, overlays: unknown), request(source, overlays: complete), request(excluded, overlays: forward),
            request(source, overlays: forward, masking: .init(selection: hidden,
                depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .any))].map(\.rasterRequest)
        let frames = try [0.0, 0.5, 2.0].map { x in
            try CartesianFrame3D(origin: .init(x: x, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        }
        let geometry = ScalarSamplingGeometry.rows(try .init(frames: frames, columns: 1,
            columnSpacing: 1, maximumRowCount: 3))
        let allVisible = try PlaneMaskReferenceTests().selection(source, bits: [7], visible: 0)
        let base = requests[0]
        for interpolation in [ScalarInterpolation.nearest, .linear] {
            requests.append(try .init(sampling: .init(field: base.sampling.field, geometry: geometry,
                depth: base.sampling.depth, interpolation: interpolation, values: .stored, reduction: .mean),
                mapping: base.mapping, mappingColorEncoding: base.mappingColorEncoding, coverage: base.coverage,
                background: base.background, outputProfile: base.outputProfile, outputIntent: base.outputIntent,
                masking: .init(selection: allVisible, depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1),
                    reduction: .any), scalarOverlays: forward))
        }
        let residency = await executor.makeVolumeResidency(identity: try .init(opaqueIdentity: identity), ledger: ledger)
        for request in requests {
            let reference = try ReferenceScalarRasterRenderer.render(request, budget: budget())
            let result = try await executor.executeScalarRasterFloat32(request: request,
                maximumSampleCount: 100, ledger: ledger, reservationIdentity: .init(opaqueIdentity: identity))
            guard case .offscreenReadback(let readback) = result.result.output else {
                throw MetalContractError.readbackValueInvalid
            }
            let actual = try stride(from: 0, to: readback.storage.count, by: 8).map { start in
                var bits: UInt64 = 0
                for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at: start + byte)) << (byte * 8) }
                return Double(bitPattern: bits)
            }
            let expected = try PlaneMaskReferenceTests().channels(reference)
            #expect(actual.count == expected.count)
            #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.000002 })
            #expect(result.result.accountedSamples == UInt64(reference.admittedSamples))
            #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
            let fieldHandle = try await residency.publishScalarFieldFloat32(request.sampling.field, values: .stored)
            let overlayHandle = try await residency.publishScalarOverlayData(#require(request.scalarOverlays), maximumByteCount: 26)
            let maskHandle: MetalResidentMaskDataHandle?
            if let masking = request.masking { maskHandle = try await residency.publishMaskData(masking.selection.data) }
            else { maskHandle = nil }
            let before = await residency.snapshot()
            let retained = try await executor.executeScalarRasterFloat32(request: request,
                residentField: fieldHandle, residency: residency, maximumSampleCount: 100, ledger: ledger,
                reservationIdentity: .init(opaqueIdentity: identity), residentMaskData: maskHandle,
                residentScalarOverlayData: overlayHandle)
            #expect(retained.result == result.result)
            #expect(retained.residentScalarOverlayData == overlayHandle)
            #expect(retained.actualAllocatedBytes + retained.residentSourceAllocatedBytes == result.actualAllocatedBytes)
            let after = await residency.snapshot()
            #expect(after.activeUseCount == 0 && after.lifetimePhysicalAllocationCount == before.lifetimePhysicalAllocationCount)
            await #expect(throws: MetalContractError.residentVolumeMissing) {
                try await executor.executeScalarRasterFloat32(request: request, residentField: fieldHandle,
                    residency: residency, maximumSampleCount: 100, ledger: ledger,
                    reservationIdentity: .init(opaqueIdentity: identity), residentMaskData: maskHandle)
            }
            #expect(await residency.snapshot().activeUseCount == 0)
            let occupied = try await ledger.reserve(.init(opaqueIdentity: identity), requestedBytes: 16384)
            await #expect(throws: StorageContractError.resourceReservationAlreadyActive) {
                try await executor.executeScalarRasterFloat32(request: request, residentField: fieldHandle,
                    residency: residency, maximumSampleCount: 100, ledger: ledger,
                    reservationIdentity: .init(opaqueIdentity: identity), residentMaskData: maskHandle,
                    residentScalarOverlayData: overlayHandle)
            }
            #expect(await residency.snapshot().activeUseCount == 0)
            try await ledger.release(occupied)
        }
        _ = try await residency.close()
        let resources = await ledger.snapshot()
        #expect(resources.residentBytes == 0 && resources.activeReservationCount == 0)
        #expect(resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes)
    }

    @MainActor
    @Test("context retains overlay data across style changes and drains its shared owner")
    func retainedContext() async throws {
        let identity = VoxeliaOpaqueIdentity(domain: try .init("voxelia.tests.scalar-overlay-context.v1"), canonicalPayload: [1])
        let context = try await MetalRenderContext(residencyIdentity: .init(opaqueIdentity: identity),
            ledgerIdentity: .init(opaqueIdentity: identity),
            resourceBudget: .init(maximumResidentBytes: 1_048_576, allocationGranularityBytes: 16384), maximumSessionCount: 1)
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let red = try RenderScalarPlaneOverlays(layers: [layer()], maximumLayers: 1, maximumRetainedBytes: 4)
        let blue = try RenderScalarPlaneOverlays(layers: [layer(blue: true)], maximumLayers: 1, maximumRetainedBytes: 4)
        let field = try await context.publishScalarFieldFloat32(.init(sourceVolume: source), values: .stored)
        let before = await context.snapshot()
        let predicted = try await context.preflightScalarOverlayData(red, maximumByteCount: 13)
        #expect(await context.snapshot().resources.lifetimeReservationCount == before.resources.lifetimeReservationCount)
        let handle = try await context.publishScalarOverlayData(red, maximumByteCount: 13)
        #expect(try await context.publishScalarOverlayData(blue, maximumByteCount: 13) == handle)
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(),
            surfaceIdentity: .init(opaqueIdentity: identity), viewport: .init(columns: 3, rows: 1))
        let session = try context.makeSession(target: target, sessionIdentity: .init(opaqueIdentity: identity),
            presentationAuthorityIdentity: .init(opaqueIdentity: identity),
            policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
                maximumPixelCount: 3, maximumSamplesPerRay: 4, maximumTotalSamples: 100,
                presentationReconstructionRadius: 0, presentationHistoryWeight: 0,
                presentationRayRaster: nil, presentationHistoryMotionScale: nil, retainsPresentationHistory: false)],
                interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
                promotionEvidenceCount: 2, initialRungIndex: 0), observationCapacity: 8)
        for style in [red, blue, red] {
            let result = try await context.executeScalarPlaneFloat32(request: request(source, overlays: style),
                residentField: field, maximumSampleCount: 9, reservationIdentity: .init(opaqueIdentity: identity),
                residentScalarOverlayData: handle)
            #expect(result.residentScalarOverlayData == handle)
            let base = try request(source, overlays: style)
            let display = try ScalarPlaneRenderRequest(sampling: base.sampling, mapping: base.mapping,
                mappingColorEncoding: base.mappingColorEncoding, coverage: base.coverage,
                background: base.background, outputProfile: .displayPremultipliedRGBA8,
                outputIntent: .presentationOnly, scalarOverlays: style)
            guard case .presented(let frame) = try await session.submit(plane: display, residentField: field,
                maximumSampleCount: 9, presentationEvidence: .scheduled, residentScalarOverlayData: handle)
            else { Issue.record("retained overlay scheduled presentation suppressed"); continue }
            #expect(frame.residentScalarOverlayData == handle && frame.presented.evidence == .scheduled)
            #expect(frame.transientPhysicalAllocationCount == 4 && frame.transientPhysicalReleaseCount == 4)
        }
        let after = await context.snapshot()
        #expect(after.residency.lifetimePhysicalAllocationCount == 2)
        #expect(after.residency.activeUseCount == 0 && after.inFlightSourceOperationCount == 0)
        #expect(after.resources.residentBytes == before.resources.residentBytes + predicted.accountedBytes)
        _ = try await context.clear(handle)
        let closed = try await context.closeAndDrain()
        #expect(closed.resources.residentBytes == 0 && closed.residency.livePhysicalAllocationCount == 0)
    }

    @Test("continuous scalar tint preserves gray at zero and unknown, and preserves base alpha")
    func pixels() throws {
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        for (bits, last) in [(UInt8(7), [1.0, 0, 0, 1]), (UInt8(3), [0.5, 0.5, 0.5, 1])] {
            let stack = try RenderScalarPlaneOverlays(layers: [layer(bits: bits)], maximumLayers: 1,
                maximumRetainedBytes: 4)
            let request = try request(source, overlays: stack)
            let result = try ReferenceScalarPlaneRenderer.render(request, budget: budget())
            #expect(try PlaneMaskReferenceTests().channels(result) == [0.5, 0.5, 0.5, 1, 0.75, 0.25, 0.25, 1] + last)
            #expect(result.admittedSamples == 9)
            #expect(try source.storage.byte(at: 1) == 1)
        }
    }

    @Test("layer order is explicit, absence preserves identity and preflight counts complete work")
    func orderAndAdmission() throws {
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let red = try layer(), blue = try layer(blue: true)
        let forward = try RenderScalarPlaneOverlays(layers: [red, blue], maximumLayers: 2, maximumRetainedBytes: 8)
        let reverse = try RenderScalarPlaneOverlays(layers: [blue, red], maximumLayers: 2, maximumRetainedBytes: 8)
        #expect(forward.contentIdentity != reverse.contentIdentity)
        let request = try request(source, overlays: forward)
        let admission = try ScalarPlaneReferenceAdmission(request: request, budget: budget())
        #expect(admission.sampleCount == 15)
        let pixels = try PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(request, budget: budget()))
        let reversed = try PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(
            self.request(source, overlays: reverse), budget: budget()))
        #expect(Array(pixels.suffix(4)) == [0, 0, 1, 1])
        #expect(Array(reversed.suffix(4)) == [1, 0, 0, 1])
        #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try ReferenceScalarPlaneRenderer.render(request, budget: .init(maximumPixelCount: 3,
                maximumSampleCount: 14, maximumWorkingBytes: 65536))
        }
        #expect(throws: ScalarPlaneContractError.workingByteBudgetExceeded) {
            try ReferenceScalarPlaneRenderer.render(request, budget: .init(maximumPixelCount: 3,
                maximumSampleCount: 15, maximumWorkingBytes: admission.workingPayloadBytes - 1))
        }
        #expect(throws: ScalarPlaneContractError.workingByteBudgetExceeded) {
            try RenderScalarPlaneOverlays(layers: [red, blue], maximumLayers: 2, maximumRetainedBytes: 7)
        }
        let baseline = try PlaneMaskReferenceTests().request(source, columns: 3)
        let absent = try self.request(source, overlays: nil)
        #expect(baseline.contentIdentity == absent.contentIdentity)
        #expect(try PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(absent, budget: budget()))
            == PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(baseline, budget: budget())))
        let gpuPlan = try MetalScalarPlanePlan(request: request, maximumSampleCount: 100)
        #expect(gpuPlan.samples == 15 && gpuPlan.scalarOverlays != nil)
        #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try MetalScalarPlanePlan(request: request, maximumSampleCount: 14)
        }
    }

    @Test("scalar overlays cannot revive excluded source or categorical visibility")
    func exclusion() throws {
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1],
            storedValueExclusion: .init(inclusiveLowerBound: 1, upperBound: 1))
        let overlays = try RenderScalarPlaneOverlays(layers: [layer()], maximumLayers: 1, maximumRetainedBytes: 4)
        let hidden = try request(source, overlays: overlays)
        #expect(try PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(hidden, budget: budget()))
            == [Double](repeating: 0, count: 12))
        let included = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let selection = try PlaneMaskReferenceTests().selection(included, bits: [0], visible: 0)
        let masked = try request(included, overlays: overlays,
            masking: .init(selection: selection, depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), reduction: .any))
        #expect(try PlaneMaskReferenceTests().channels(ReferenceScalarPlaneRenderer.render(masked, budget: budget()))
            == [Double](repeating: 0, count: 12))
    }

    private func layer(bits: UInt8? = 7, blue: Bool = false) throws -> RenderScalarPlaneOverlays.Layer {
        let values = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [0, 50, 100])
        let mask: BinaryVoxelMask?
        if let bits {
            mask = try BinaryVoxelMask(packedBits: .init(copying: [bits], budget: .init(maximumBytes: 1)),
                geometry: values.geometry, sourceIdentity: values.sourceIdentity)
        } else { mask = nil }
        return try .init(overlay: .init(volume: values, component: 0, assessment: mask,
            mapping: .init(centre: 50, width: 100, function: .linearExact),
            color: .init(red: blue ? 0 : 1, green: 0, blue: blue ? 1 : 0, opacity: 1), maximumRetainedBytes: 4),
            depthOffset: 0)
    }

    private func request(_ source: NativeScalarVolume, overlays: RenderScalarPlaneOverlays?,
                         masking: RenderPlaneMasking? = nil) throws -> ScalarPlaneRenderRequest {
        let base = try PlaneMaskReferenceTests().request(source, columns: 3, masking: masking)
        return try .init(sampling: base.sampling, mapping: base.mapping, mappingColorEncoding: base.mappingColorEncoding,
            coverage: base.coverage, background: base.background, outputProfile: base.outputProfile,
            outputIntent: base.outputIntent, masking: masking, scalarOverlays: overlays)
    }

    private func budget() throws -> ScalarPlaneReferenceBudget {
        try .init(maximumPixelCount: 3, maximumSampleCount: 100, maximumWorkingBytes: 65536)
    }
}
