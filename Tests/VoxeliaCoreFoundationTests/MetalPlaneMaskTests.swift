// SPDX-License-Identifier: MIT
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaStorage
@unsafe @preconcurrency import QuartzCore

@Suite("Plane masks through shared Metal execution", .serialized)
struct MetalPlaneMaskTests {
    private let reference = PlaneMaskReferenceTests()

    @Test("CPU/GPU masks agree for scalar and categorical reductions, nearest ties and exclusion")
    func parity() async throws {
        let executor = try MetalVolumeExecutor()
        let source = try PH03Fixture.volume(dimensions: (2, 1, 3), values: [0, 1, 2, 0, 1, 2],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let slab = try ScalarSamplingDepth(firstOffset: -0.5, lastOffset: 2.5, sampleCount: 7)
        var cases = 0
        for outside in [false, true] {
            let selected = try reference.selection(source, bits: [0b001001, 0b010010], visible: 0, outside: outside)
            for reduction in [RenderMaskDepthReduction.any, .all] {
                for maskDepth in [try reference.depth(0.5), slab] {
                    let masking = try RenderPlaneMasking(selection: selected, depth: maskDepth, reduction: reduction)
                    for scalar in [ScalarSampleReduction.maximum, .minimum, .mean] {
                        for interpolation in [ScalarInterpolation.nearest, .linear] {
                            let request = try reference.request(source, columns: 5, origin: .init(x: -0.5, y: 0, z: 0),
                                spacing: 0.5, scalarDepth: slab, reduction: scalar, interpolation: interpolation,
                                masking: masking, background: .init(red: 0, green: 0, blue: 1, opacity: 0.25))
                            let ledger = try ledger()
                            let actual = try await executor.executeScalarPlaneFloat32(request: request,
                                maximumSampleCount: 512, ledger: ledger, reservationIdentity: .init(opaqueIdentity: id("frame")))
                            try compare(actual.result, with: request)
                            #expect(actual.residentMaskData == nil && actual.residentField == nil)
                            #expect(await ledger.snapshot().residentBytes == 0)
                            cases += 1
                        }
                    }
                }
            }
        }
        #expect(cases == 48)
    }

    @Test("original mask geometry remains independent of a derived scalar grid on the GPU")
    func independentGeometry() async throws {
        let scalar = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let maskField = try PH03Fixture.volume(dimensions: .init(x: 1, y: 1, z: 1), values: [1],
            origin: .init(x: 1, y: 0, z: 0), spacing: .init(x: 2, y: 1, z: 1))
        let executor = try MetalVolumeExecutor()
        for outside in [false, true] {
            let selected = try reference.selection(maskField, bits: [1], visible: 0, outside: outside)
            let request = try reference.request(scalar, columns: 3,
                masking: .init(selection: selected, depth: reference.depth(0), reduction: .any))
            let ledger = try ledger()
            let result = try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 16,
                ledger: ledger, reservationIdentity: .init(opaqueIdentity: id("independent-grid")))
            try compare(result.result, with: request)
            #expect(await ledger.snapshot().residentBytes == 0)
        }
    }

    @Test("zero tint preserves encoded ties; linear RGB tint crosses the sRGB attachment once")
    func encodedTint() async throws {
        let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 1])
        let selected = try reference.selection(source, bits: [1])
        let base = try reference.request(source, columns: 2)
        let constant = try ScalarDisplayPipeline(mapping: .lookupTable(.init(
            table: .init(inputOrigin: 0, inputStep: 1, values: [0.3], interpolation: .nearest),
            outputRange: .normalized)))
        for opacity in [0.0, 0.5] {
            let style = try RenderVolumeMasking(data: selected.data, visibilityMaskIndex: nil, visibleOutsideMask: false,
                appearances: [.init(maskIndex: 0, value: .init(red: 1, green: 0, blue: 0, opacity: opacity))],
                maximumAppearanceCount: 1)
            for (rounding, tie): (ScalarPlaneOutputRounding, UInt8) in [(.nearestEven, 76), (.nearestAwayFromZero, 77)] {
                func request(_ intent: RenderOutputIntent) throws -> ScalarPlaneRenderRequest {
                    try .init(sampling: base.sampling, mapping: .intensity(constant), mappingColorEncoding: .iecSRGB,
                        coverage: base.coverage, background: base.background, outputProfile: .displayPremultipliedRGBA8,
                        outputIntent: intent, rounding: rounding,
                        masking: .init(selection: style, depth: reference.depth(0), reduction: .any))
                }
                let observed = try await MetalScalarPlanePresentationTests().attachmentPixels(request(.presentationOnly))
                let cpu = try reference.render(request(.offscreenReadback))
                let expected = try (0..<cpu.readback.storage.count).map { try cpu.readback.storage.byte(at: $0) }
                #expect(zip(observed, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
                #expect(Array(observed[4..<8]) == [tie, tie, tie, 255])
                if opacity == 0 { #expect(Array(observed[0..<4]) == [tie, tie, tie, 255]) }
                else { #expect(observed[0] > observed[1] && observed[1] == observed[2]) }
            }
        }
    }

    @Test("resident plane styles reuse source and masks; missing, foreign and revoked masks release both uses")
    @MainActor
    func retainedReadback() async throws {
        let context = try await self.context("first"), other = try await self.context("second")
        do {
            let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 1])
            let selected = try reference.selection(source, bits: [1, 3])
            let field = try await context.publishScalarFieldFloat32(.init(sourceVolume: source), values: .stored)
            let mask = try await context.publishMaskData(selected.data)
            let foreign = try await other.publishMaskData(selected.data)
            for reversed in [false, true] {
                let style = try RenderVolumeMasking(data: selected.data, visibilityMaskIndex: nil, visibleOutsideMask: false,
                    appearances: reversed ? selected.appearances.reversed() : selected.appearances, maximumAppearanceCount: 2)
                let masking = try RenderPlaneMasking(selection: style, depth: reference.depth(0), reduction: .any)
                let request = try reference.request(source, columns: 2, masking: masking)
                let actual = try await context.executeScalarPlaneFloat32(request: request, residentField: field,
                    maximumSampleCount: 16, reservationIdentity: .init(opaqueIdentity: id("context-frame")), residentMaskData: mask)
                try compare(actual.result, with: request)
                let state = await context.snapshot()
                #expect(actual.residentMaskData == mask && actual.residentSourceAllocatedBytes == state.residency.actualResidentBytes)
                #expect(state.residency.lifetimePublicationCount == 2 && state.residency.activeUseCount == 0)
                for handle in [nil, foreign] {
                    await #expect(throws: (any Error).self) {
                        try await context.executeScalarPlaneFloat32(request: request, residentField: field,
                            maximumSampleCount: 16, reservationIdentity: .init(opaqueIdentity: id("refused-frame")),
                            residentMaskData: handle)
                    }
                    #expect(await context.snapshot().residency.activeUseCount == 0)
                }
            }
            let masked = try reference.request(source, masking: .init(selection: selected, depth: reference.depth(0), reduction: .any))
            _ = try await context.clear(mask)
            await #expect(throws: (any Error).self) {
                try await context.executeScalarPlaneFloat32(request: masked, residentField: field,
                    maximumSampleCount: 16, reservationIdentity: .init(opaqueIdentity: id("revoked")), residentMaskData: mask)
            }
            #expect(await context.snapshot().residency.activeUseCount == 0)
            try await context.closeAndDrain()
            try await other.closeAndDrain()
        } catch { _ = try? await context.closeAndDrain(); _ = try? await other.closeAndDrain(); throw error }
        #expect(await context.snapshot().resources.residentBytes == 0)
        #expect(await other.snapshot().resources.residentBytes == 0)
    }

    @Test("plane and mask work is admitted before allocation and unrepresentable mask depth refuses")
    func admission() async throws {
        let executor = try MetalVolumeExecutor(), ledger = try ledger()
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
        let selected = try reference.selection(source, bits: [1], visible: 0)
        let masking = try RenderPlaneMasking(selection: selected, depth: reference.depth(0), reduction: .any)
        let request = try reference.request(source, masking: masking)
        await #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try await executor.executeScalarPlaneFloat32(request: request, maximumSampleCount: 2,
                ledger: ledger, reservationIdentity: .init(opaqueIdentity: id("too-much-work")))
        }
        let tiny = try RenderPlaneMasking(selection: selected, depth: reference.depth(1e-50), reduction: .any)
        await #expect(throws: MetalContractError.deviceMaskingNotRepresentable) {
            try await executor.executeScalarPlaneFloat32(request: reference.request(source, masking: tiny), maximumSampleCount: 3,
                ledger: ledger, reservationIdentity: .init(opaqueIdentity: id("collapsed-depth")))
        }
        for depth in [
            try ScalarSamplingDepth(firstOffset: -3e38, lastOffset: 3e38, sampleCount: 3),
            try ScalarSamplingDepth(firstOffset: 1e8, lastOffset: 1e8 + 1, sampleCount: 3),
        ] {
            let unrepresentable = try RenderPlaneMasking(selection: selected, depth: depth, reduction: .any)
            await #expect(throws: MetalContractError.deviceMaskingNotRepresentable) {
                try await executor.executeScalarPlaneFloat32(request: reference.request(source, masking: unrepresentable),
                    maximumSampleCount: 7, ledger: ledger, reservationIdentity: .init(opaqueIdentity: id("depth-span")))
            }
        }
        #expect(await ledger.snapshot().lifetimeReservationCount == 0)
    }

    @Test("scheduled presentation shares mask ownership and balances physical allocations on refusal")
    @MainActor
    func presentation() async throws {
        let context = try await context("presentation")
        let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 1])
        let selected = try reference.selection(source, bits: [1, 3])
        let base = try reference.request(source, columns: 2,
            masking: .init(selection: selected, depth: reference.depth(0), reduction: .any))
        let request = try ScalarPlaneRenderRequest(sampling: base.sampling, mapping: base.mapping,
            mappingColorEncoding: base.mappingColorEncoding, coverage: base.coverage, background: base.background,
            outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly, masking: base.masking)
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: .init(opaqueIdentity: id("surface")),
            viewport: request.viewport)
        let session = try context.makeSession(target: target, sessionIdentity: .init(opaqueIdentity: id("session")),
            presentationAuthorityIdentity: .init(opaqueIdentity: id("authority")), policyConfiguration: .init(qualityRungs: [.init(sampleStepLength: 1, referenceSampleLength: 1,
                maximumPixelCount: 16, maximumSamplesPerRay: 4, maximumTotalSamples: 64,
                presentationReconstructionRadius: 0, presentationHistoryWeight: 0,
                presentationRayRaster: nil, presentationHistoryMotionScale: nil, retainsPresentationHistory: true)],
                interactiveBudget: .init(nanoseconds: 1_000_000_000), settledBudget: .init(nanoseconds: 1_000_000_000),
                promotionEvidenceCount: 2, initialRungIndex: 0))
        do {
            let field = try await context.publishScalarFieldFloat32(request.sampling.field, values: .stored)
            let mask = try await context.publishMaskData(selected.data)
            let result = try await session.submit(plane: request, residentField: field, maximumSampleCount: 16,
                presentationEvidence: .scheduled, residentMaskData: mask)
            guard case .presented(let observed) = result else { Issue.record("mask plane was not scheduled"); try await context.closeAndDrain(); return }
            #expect(observed.presented.evidence == .scheduled && observed.residentMaskData == mask)
            #expect(observed.transientPhysicalAllocationCount == 4 && observed.transientPhysicalReleaseCount == 4)
            target.setActive(false)
            await #expect(throws: MetalContractError.presentationTargetInactive) {
                try await session.submit(plane: request, residentField: field, maximumSampleCount: 16,
                    presentationEvidence: .scheduled, residentMaskData: mask)
            }
            #expect(await context.snapshot().residency.activeUseCount == 0)
            try await context.closeAndDrain()
        } catch { _ = try? await context.closeAndDrain(); throw error }
        let closed = await context.snapshot()
        #expect(closed.resources.residentBytes == 0 && closed.residency.livePhysicalAllocationCount == 0)
    }

    private func compare(_ result: ScalarPlaneExecutionResult, with request: ScalarPlaneRenderRequest) throws {
        guard case .offscreenReadback(let readback) = result.output else { Issue.record("missing readback"); return }
        let actual = try stride(from: 0, to: readback.storage.count, by: 8).map { start in
            var bits: UInt64 = 0
            for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at: start + byte)) << (byte * 8) }
            return Double(bitPattern: bits)
        }
        let cpu = try ReferenceScalarPlaneRenderer.render(request,
            budget: .init(maximumPixelCount: 16, maximumSampleCount: 512, maximumWorkingBytes: 8192))
        let expected = try reference.channels(cpu)
        #expect(actual.count == expected.count)
        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.00001 })
        #expect(result.requestIdentity == request.contentIdentity && result.accountedSamples == UInt64(cpu.admittedSamples))
    }

    private func id(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
        try .init(domain: .init("voxelia.tests.plane-mask.v1"), canonicalPayload: Array(suffix.utf8))
    }
    private func ledger() throws -> BoundedResourceLedger {
        try .init(ledgerIdentity: .init(opaqueIdentity: id("ledger")),
            budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    }
    @MainActor private func context(_ name: String) async throws -> MetalRenderContext {
        try await .init(residencyIdentity: .init(opaqueIdentity: id(name)), ledgerIdentity: .init(opaqueIdentity: id(name)),
            resourceBudget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    }
}
