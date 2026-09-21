// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage
@testable import VoxeliaMetal

struct MixedPlaneOverlayReferenceTests {
    let forward: [RenderPlaneOverlayOrder.Entry] = [.maskAppearance(0), .scalarLayer(0), .maskAppearance(1)]

    @Test("mixed tint preserves explicit interleaving and full work admission")
    func interleaving() throws {
        let request = try request(entries: forward)
        let rendered = try PlaneMaskReferenceTests().render(request)
        #expect(try PlaneMaskReferenceTests().channels(rendered) == [0.28125, 0.46875, 0.34375, 1])
        #expect(rendered.admittedSamples == 5)
        let reverse = try self.request(entries: forward.reversed())
        #expect(try PlaneMaskReferenceTests().channels(PlaneMaskReferenceTests().render(reverse))
            == [0.59375, 0.34375, 0.15625, 1])
        #expect(request.contentIdentity != reverse.contentIdentity)
        #expect(request.overlayOrder == request.rasterRequest.overlayOrder)
        #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try ReferenceScalarPlaneRenderer.render(request,
                budget: .init(maximumPixelCount: 1, maximumSampleCount: 4, maximumWorkingBytes: 8192))
        }
    }

    @Test("absent order retains categorical last-winner then scalar tint")
    func legacy() throws {
        let legacy = try request(entries: nil)
        #expect(legacy.overlayOrder == nil)
        #expect(try PlaneMaskReferenceTests().channels(PlaneMaskReferenceTests().render(legacy))
            == [0.1875, 0.6875, 0.3125, 1])
    }

    @Test("unknown scalar coverage and hidden base cannot be revived by ordered tint")
    func coverage() throws {
        let unknown = try request(entries: forward, assessed: false)
        #expect(try PlaneMaskReferenceTests().channels(PlaneMaskReferenceTests().render(unknown))
            == [0.5625, 0.1875, 0.4375, 1])
        let hidden = try request(entries: forward, hidden: true)
        #expect(try PlaneMaskReferenceTests().channels(PlaneMaskReferenceTests().render(hidden)) == [0, 0, 0, 0])
    }

    @Test("request refuses order bound to a different input cardinality")
    func mismatchedBinding() {
        #expect(throws: RenderingContractError.invalidVolumeMasking) {
            try request(entries: [.scalarLayer(0)], maskCount: 0)
        }
    }

    @Test("Metal mixed order matches the reference through existing resident resources")
    func metalParity() async throws {
        let identity = VoxeliaOpaqueIdentity(domain: try .init("voxelia.tests.mixed-overlay.v1"), canonicalPayload: [1])
        let ledger = BoundedResourceLedger(ledgerIdentity: try .init(opaqueIdentity: identity),
            budget: try .init(maximumResidentBytes: 1_048_576, allocationGranularityBytes: 16384))
        let executor = try MetalVolumeExecutor()
        let residency = await executor.makeVolumeResidency(identity: try .init(opaqueIdentity: identity), ledger: ledger)
        var requests = try [request(entries: forward), request(entries: forward.reversed()),
            request(entries: forward, assessed: false), request(entries: forward, hidden: true), request(entries: nil)]
            .map(\.rasterRequest)
        let base = requests[0]
        let frames = try [-0.5, 0.0, 0.5, 0.5.nextUp].map { x in
            try CartesianFrame3D(origin: .init(x: x, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        }
        let rows = ScalarSamplingGeometry.rows(try .init(frames: frames, columns: 1,
            columnSpacing: 1, maximumRowCount: 4))
        for interpolation in [ScalarInterpolation.nearest, .linear] {
            for geometry in [base.sampling.geometry, rows] {
                for mode in 0..<3 {
                    let masking = mode == 2 ? nil : base.masking
                    let overlays = mode == 1 ? nil : base.scalarOverlays
                    let entries: [RenderPlaneOverlayOrder.Entry] = mode == 1
                        ? [.maskAppearance(1), .maskAppearance(0)] : mode == 2 ? [.scalarLayer(0)] : forward
                    requests.append(try .init(sampling: .init(field: base.sampling.field, geometry: geometry,
                        depth: base.sampling.depth, interpolation: interpolation, values: .stored, reduction: .mean),
                        mapping: base.mapping, mappingColorEncoding: base.mappingColorEncoding, coverage: base.coverage,
                        background: base.background, outputProfile: base.outputProfile, outputIntent: base.outputIntent,
                        masking: masking, scalarOverlays: overlays,
                        overlayOrder: .init(entries: entries, maskAppearanceCount: mode == 2 ? 0 : 2,
                            scalarLayerCount: mode == 1 ? 0 : 1, maximumLayers: 3)))
                }
            }
        }
        for request in requests {
            let reference = try ReferenceScalarRasterRenderer.render(request,
                budget: .init(maximumPixelCount: 4, maximumSampleCount: 64, maximumWorkingBytes: 8192))
            let expected = try PlaneMaskReferenceTests().channels(reference)
            let field = try await residency.publishScalarFieldFloat32(request.sampling.field, values: .stored)
            let mask: MetalResidentMaskDataHandle?
            if let masking = request.masking { mask = try await residency.publishMaskData(masking.selection.data) }
            else { mask = nil }
            let overlay: MetalResidentScalarOverlayDataHandle?
            if let overlays = request.scalarOverlays {
                overlay = try await residency.publishScalarOverlayData(overlays, maximumByteCount: 32)
            } else { overlay = nil }
            let result = try await executor.executeScalarRasterFloat32(request: request, residentField: field,
                residency: residency, maximumSampleCount: 64, ledger: ledger,
                reservationIdentity: .init(opaqueIdentity: identity), residentMaskData: mask,
                residentScalarOverlayData: overlay)
            guard case .offscreenReadback(let readback) = result.result.output else {
                Issue.record("Missing mixed overlay readback"); continue
            }
            let actual = try stride(from: 0, to: readback.storage.count, by: 8).map { start in
                var bits: UInt64 = 0
                for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at: start + byte)) << (byte * 8) }
                return Double(bitPattern: bits)
            }
            #expect(actual.count == expected.count)
            #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.000002 })
            #expect(result.result.accountedSamples == UInt64(reference.admittedSamples))
            #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
            #expect(await residency.snapshot().activeUseCount == 0)
        }
        _ = try await residency.close()
        #expect(await ledger.snapshot().residentBytes == 0)
    }

    @Test("ordered metadata is included exactly once in the existing controls allocation")
    func packetAccounting() throws {
        let legacy = try MetalScalarPlanePlan(request: request(entries: nil), maximumSampleCount: 5)
        let ordered = try MetalScalarPlanePlan(request: request(entries: forward), maximumSampleCount: 5)
        #expect(ordered.counts.count == legacy.counts.count + 4)
        #expect(ordered.lengths[2] == legacy.lengths[2] + 64)
        #expect(ordered.errorRow == ordered.counts.count - 1)
        #expect(ordered.samples == legacy.samples)
        #expect(ordered.vectors == legacy.vectors)
        #expect(ordered.lengths.enumerated().allSatisfy { $0.offset == 2 || $0.element == legacy.lengths[$0.offset] })
    }

    private func request(entries: [RenderPlaneOverlayOrder.Entry]?, assessed: Bool = true,
                         hidden: Bool = false, maskCount: Int = 2) throws -> ScalarPlaneRenderRequest {
        let fixture = PlaneMaskReferenceTests()
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
        let selection = try fixture.selection(source, bits: hidden ? [0, 1] : [1, 1], visible: hidden ? 0 : nil)
        let masking = try RenderPlaneMasking(selection: selection, depth: fixture.depth(0), reduction: .any)
        let base = try fixture.request(source, masking: masking)
        let assessment = try BinaryVoxelMask(packedBits: .init(copying: [assessed ? 1 : 0],
            budget: .init(maximumBytes: 1)), geometry: source.geometry, sourceIdentity: source.sourceIdentity)
        let overlay = try RenderScalarOverlay(volume: source, component: 0, assessment: assessment,
            mapping: .init(centre: 1, width: 2, function: .linearExact),
            color: .init(red: 0, green: 1, blue: 0, opacity: 1), maximumRetainedBytes: 32)
        let layers = try RenderScalarPlaneOverlays(layers: [.init(overlay: overlay, depthOffset: 0)],
            maximumLayers: 1, maximumRetainedBytes: 32)
        let order = try entries.map { try RenderPlaneOverlayOrder(entries: $0, maskAppearanceCount: maskCount,
            scalarLayerCount: 1, maximumLayers: 3) }
        return try .init(sampling: base.sampling, mapping: base.mapping,
            mappingColorEncoding: base.mappingColorEncoding, coverage: base.coverage, background: base.background,
            outputProfile: base.outputProfile, outputIntent: base.outputIntent, masking: masking,
            scalarOverlays: layers, overlayOrder: order)
    }
}
