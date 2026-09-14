// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Visibility complement after categorical projection", .serialized)
struct MaskVisibilityComplementTests {
    private let reference = PlaneMaskReferenceTests()

    @Test("inside and half-open outside admission are independent of complement")
    func volumeTruthTable() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 1])
        for inverted in [false, true] {
            for outside in [false, true] {
                let selection = try selection(source, bits: 1, inverted: inverted, outside: outside)
                let sampler = try RenderVolumeMaskingSampler(masking: selection)
                for (x, expected): (Double, Bool) in [(-0.5001, outside), (-0.5, !inverted),
                    (0.4999, !inverted), (0.5, inverted), (1.4999, inverted), (1.5, outside)] {
                    let point = try FinitePoint3D(x: x, y: 0, z: 0)
                    #expect(try sampler.allows(point) == expected)
                }
                #expect(try sampler.appearance(at: .init(x: 0, y: 0, z: 0)) == selection.appearances[0].value)
                #expect(try sampler.appearance(at: .init(x: 1, y: 0, z: 0)) == nil)
            }
        }
    }

    @Test("any/all truth tables complement once after projection and never invert tint")
    func projectedTruthTable() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [1, 1, 1])
        let depth = try ScalarSamplingDepth(firstOffset: 0, lastOffset: 2, sampleCount: 3)
        let grid = try reference.request(source).sampling.grid
        for bits: UInt8 in 0...7 {
            for inverted in [false, true] {
                let selection = try selection(source, bits: bits, inverted: inverted)
                for reduction in [RenderMaskDepthReduction.any, .all] {
                    let mask = try RenderPlaneMasking(selection: selection, depth: depth, reduction: reduction)
                    let sampler = try RenderPlaneMaskingSampler(masking: mask, grid: grid)
                    let projected = reduction == .any ? bits != 0 : bits == 7
                    #expect(try sampler.allows(column: 0, row: 0) == (projected != inverted))
                    #expect(try sampler.appearance(column: 0, row: 0) == (projected ? selection.appearances[0].value : nil))
                    let request = try reference.request(source, masking: mask)
                    let expected: [Double] = projected == inverted ? [0, 0, 0, 0]
                        : (projected ? [0.75, 0.25, 0.25, 1] : [0.5, 0.5, 0.5, 1])
                    #expect(try reference.channels(reference.render(request)) == expected)
                }
            }
        }
    }

    @Test("outside final admission participates explicitly in mixed and entirely outside slabs")
    func projectedOutside() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [1])
        let grid = try reference.request(source).sampling.grid
        for bits: UInt8 in 0...1 {
            for inverted in [false, true] {
                for outside in [false, true] {
                    let selection = try selection(source, bits: bits, inverted: inverted, outside: outside)
                    for reduction in [RenderMaskDepthReduction.any, .all] {
                        for entirelyOutside in [false, true] {
                            let depth = try ScalarSamplingDepth(firstOffset: entirelyOutside ? 1 : 0,
                                lastOffset: 2, sampleCount: entirelyOutside ? 2 : 3)
                            let mask = try RenderPlaneMasking(selection: selection, depth: depth, reduction: reduction)
                            let sampler = try RenderPlaneMaskingSampler(masking: mask, grid: grid)
                            // Independent Boolean oracle: complement swaps admission AND/OR.
                            let admittedInside = (bits == 1) != inverted
                            let admissionUsesOr = (reduction == .any) != inverted
                            let expected = entirelyOutside ? outside
                                : (admissionUsesOr ? admittedInside || outside : admittedInside && outside)
                            #expect(try sampler.allows(column: 0, row: 0) == expected)
                        }
                    }
                }
            }
        }
    }

    @Test("default canonical identity, immutable bytes, work and six base rows remain stable")
    func identityAndFootprint() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [1, 1, 1])
        let normal = try reference.selection(source, bits: [2], visible: 0)
        let inverted = try selection(source, bits: 2, inverted: true)
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.rendering.volume-masking.v1"))
        encoder.append(normal.data.contentIdentity)
        encoder.append(true)
        encoder.append(UInt64(0))
        encoder.append(false)
        encoder.append(UInt64(1))
        encoder.append(UInt64(0))
        for value in [1.0, 0, 0, 0.5] { try encoder.append(value) }
        #expect(normal.contentIdentity == encoder.finalize())
        #expect(inverted.contentIdentity != normal.contentIdentity)
        #expect(inverted.data == normal.data && inverted.data.packedByteCount == 1)
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let originalRows = try MetalVolumeMasking.rows(normal, origin: origin)
        var invertedRows = try MetalVolumeMasking.rows(inverted, origin: origin)
        #expect(invertedRows.count == 8 && invertedRows[5].w == 1)
        invertedRows[5].w = 0
        #expect(invertedRows == originalRows)
        let depth = try ScalarSamplingDepth(firstOffset: 0, lastOffset: 2, sampleCount: 3)
        let a = try RenderPlaneMasking(selection: normal, depth: depth, reduction: .any)
        let b = try RenderPlaneMasking(selection: inverted, depth: depth, reduction: .any)
        #expect(try a.maximumSampleCount(pixelCount: 4) == b.maximumSampleCount(pixelCount: 4))
        #expect(try a.samplerPayloadBytes == b.samplerPayloadBytes)
        #expect(throws: RenderingContractError.invalidVolumeMasking) {
            try RenderVolumeMasking(data: normal.data, visibilityMaskIndex: nil, visibleOutsideMask: false,
                invertsVisibility: true, appearances: [], maximumAppearanceCount: 0)
        }
    }

    @Test("Metal plane complement agrees with CPU under projection, exclusion, outside policy and shared residency")
    @MainActor
    func planeGPU() async throws {
        let context = try await MetalRenderContext(residencyIdentity: .init(opaqueIdentity: identity("owner")),
            ledgerIdentity: .init(opaqueIdentity: identity("ledger")),
            resourceBudget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        do {
            let source = try PH03Fixture.volume(dimensions: (2, 1, 3), values: [0, 1, 2, 0, 1, 2],
                storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
            let base = try reference.request(source)
            let field = try await context.publishScalarFieldFloat32(base.sampling.field, values: .stored)
            let data = try selection(source, bits: 18, inverted: false).data
            let resident = try await context.publishMaskData(data)
            var cases = 0
            for inverted in [false, true] {
                for outside in [false, true] {
                    let selection = try selection(source, bits: 18, inverted: inverted, outside: outside)
                    for reduction in [RenderMaskDepthReduction.any, .all] {
                        for maskDepth in [try reference.depth(0.5),
                            try ScalarSamplingDepth(firstOffset: -0.5, lastOffset: 2.5, sampleCount: 7)] {
                            for scalar in [ScalarSampleReduction.maximum, .minimum, .mean] {
                                let request = try reference.request(source, columns: 5, origin: .init(x: -0.5, y: 0, z: 0),
                                    spacing: 0.5, scalarDepth: maskDepth, reduction: scalar,
                                    masking: .init(selection: selection, depth: maskDepth, reduction: reduction))
                                let output = try await context.executeScalarPlaneFloat32(request: request, residentField: field,
                                    maximumSampleCount: 512, reservationIdentity: .init(opaqueIdentity: identity("frame")),
                                    residentMaskData: resident)
                                guard case .offscreenReadback(let readback) = output.result.output else {
                                    Issue.record("Missing plane output"); continue
                                }
                                let actual = try values(readback.storage)
                                let expected = try reference.channels(ReferenceScalarPlaneRenderer.render(request,
                                    budget: .init(maximumPixelCount: 16, maximumSampleCount: 512, maximumWorkingBytes: 8192)))
                                #expect(actual.count == expected.count)
                                #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-5 })
                                #expect(output.residentMaskData == resident)
                                #expect(await context.snapshot().residency.lifetimePublicationCount == 2)
                                #expect(await context.snapshot().residency.activeUseCount == 0)
                                cases += 1
                            }
                        }
                    }
                }
            }
            #expect(cases == 48)
            try await context.closeAndDrain()
        } catch { _ = try? await context.closeAndDrain(); throw error }
        #expect(await context.snapshot().resources.residentBytes == 0)
    }

    @Test("Metal volume complement preserves original geometry, scalar exclusion and ordered appearance")
    func volumeGPU() async throws {
        let executor = try MetalVolumeExecutor()
        let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: identity("volume-ledger")),
            budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        for excluded in [false, true] {
            let source = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 1, 1, 1, 1, 1, 1, 1],
                storedValueExclusion: excluded ? .init(inclusiveLowerBound: 0, upperBound: 0) : .none)
            let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 0, y: 0, z: -0.5),
                columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
                viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 2)
            let color = try RenderLinearRGBA(red: 0.25, green: 0.5, blue: 1, opacity: 0.25)
            let transfer = try RenderTransferFunction(controlPoints: [.init(scalar: 0, value: color), .init(scalar: 2, value: color)])
            let referenceTransfer = try PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25), high: (2, 0.25, 0.5, 1, 0.25))
            for outside in [false, true] {
                for shifted in [false, true] {
                    let field = try PH03Fixture.volume(dimensions: .init(x: 1, y: 1, z: 2), values: [1, 1],
                        origin: .init(x: shifted ? 1 : 0, y: 0, z: 0), spacing: .init(x: 1, y: 1, z: 1))
                    for inverted in [false, true] {
                        let selection = try selection(field, bits: 2, inverted: inverted, outside: outside)
                        let request = try RenderRequest(scene: .init(volume: source, camera: camera, transferFunction: transfer,
                            background: .init(red: 0, green: 0, blue: 0, opacity: 0), masking: selection),
                            viewport: .init(columns: 2, rows: 1), quality: .init(sampleStepLength: 1, referenceSampleLength: 1,
                                maximumPixelCount: 2, maximumSamplesPerRay: 2, maximumTotalSamples: 4),
                            outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
                        let output = try await executor.execute(request: request, ledger: ledger,
                            reservationIdentity: .init(opaqueIdentity: identity("volume-frame")))
                        guard case .offscreenReadback(let readback) = output.result.output else {
                            Issue.record("Missing volume output"); continue
                        }
                        let actual = try values(readback.storage)
                        #expect(actual.count == 8)
                        for column in 0..<2 {
                            let expected = try ReferenceVolumeRenderer.integrate(volume: source,
                                ray: camera.ray(column: column, row: 0, viewport: request.viewport),
                                transferFunction: referenceTransfer, plan: .init(stepLength: 1, referenceLength: 1), masking: selection)
                            for (lane, value) in [expected.red, expected.green, expected.blue, expected.opacity].enumerated() {
                                #expect(abs(actual[column * 4 + lane] - value) < 1e-6)
                            }
                        }
                        #expect(await ledger.snapshot().residentBytes == 0)
                    }
                }
            }
        }
    }

    private func selection(_ source: NativeScalarVolume, bits: UInt8, inverted: Bool,
                           outside: Bool = false) throws -> RenderVolumeMasking {
        let base = try reference.selection(source, bits: [bits], visible: 0, outside: outside)
        return try .init(data: base.data, visibilityMaskIndex: 0, visibleOutsideMask: outside,
            invertsVisibility: inverted, appearances: base.appearances, maximumAppearanceCount: 1)
    }

    private func identity(_ name: String) throws -> VoxeliaOpaqueIdentity {
        try .init(domain: .init("voxelia.tests.visibility-complement.v1"), canonicalPayload: Array(name.utf8))
    }

    private func values(_ storage: ImmutableByteStorage) throws -> [Double] {
        try stride(from: 0, to: storage.count, by: 8).map { start in
            var bits: UInt64 = 0
            for byte in 0..<8 { bits |= UInt64(try storage.byte(at: start + byte)) << (byte * 8) }
            return Double(bitPattern: bits)
        }
    }
}
