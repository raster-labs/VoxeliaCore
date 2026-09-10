// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif
import Foundation
@unsafe @preconcurrency import QuartzCore
import VoxeliaExecution
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaImaging
import VoxeliaInteraction
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Independent masks through the shared volume renderer")
struct VolumeMaskRenderingTests {
    @Test("selection and overlap order have analytical premultiplied results")
    func analytical() throws {
        let volume = try volume()
        let data = try data(volume.geometry)
        let blue = try color(0, 0, 1, 0.5)
        let red = try color(1, 0, 0, 0.5)
        // Bit zero in every plane selects x=0,y=0. All other samples are rejected.
        let masking = try RenderVolumeMasking(data: data, visibilityMaskIndex: 0, visibleOutsideMask: false,
            appearances: [.init(maskIndex: 0, value: red), .init(maskIndex: 1, value: blue)], maximumAppearanceCount: 2)
        let pixel = try ReferenceVolumeRenderer.integrate(volume: volume,
            ray: PH03Fixture.ray(x: 0, y: 0, length: 4), transferFunction: transfer(),
            plan: .init(stepLength: 1, referenceLength: 1), masking: masking)
        // The second field selects only z=1. Samples are red, blue, red, red.
        #expect(abs(pixel.red - 0.6875) < 1e-12)
        #expect(abs(pixel.blue - 0.25) < 1e-12)
        #expect(abs(pixel.opacity - 0.9375) < 1e-12)
        let rejected = try ReferenceVolumeRenderer.integrate(volume: volume,
            ray: PH03Fixture.ray(x: 1, y: 0, length: 4), transferFunction: transfer(),
            plan: .init(stepLength: 1, referenceLength: 1), masking: masking)
        #expect(rejected.opacity == 0)
        #expect(try volume.calibratedIncludedValue(x: 0, y: 0, z: 1) == 8)
        let reversed = try RenderVolumeMasking(data: data, visibilityMaskIndex: nil, visibleOutsideMask: false,
            appearances: masking.appearances.reversed(), maximumAppearanceCount: 2)
        #expect(try RenderVolumeMaskingSampler(masking: reversed).appearance(at: .init(x: 0, y: 0, z: 1)) == red)
        #expect(masking.contentIdentity != reversed.contentIdentity)
        #expect(masking.data.contentIdentity == reversed.data.contentIdentity)
    }

    @Test("admission binds full geometry and caller budgets before upload")
    func contracts() throws {
        let volume = try volume(), data = try data(volume.geometry)
        #expect(throws: RenderingContractError.volumeMaskBudgetExceeded) {
            try RenderVolumeMaskData(masks: data.masks, maximumMaskCount: 1, maximumPackedBytes: 4)
        }
        #expect(throws: RenderingContractError.volumeMaskBudgetExceeded) {
            try RenderVolumeMaskData(masks: data.masks, maximumMaskCount: 2, maximumPackedBytes: 3)
        }
        #expect(throws: RenderingContractError.invalidVolumeMasking) {
            try RenderVolumeMasking(data: data, visibilityMaskIndex: 2, visibleOutsideMask: false,
                appearances: [], maximumAppearanceCount: 0)
        }
        let shifted = try geometry(origin: .init(x: 1, y: 0, z: 0))
        #expect(throws: ImagingContractError.maskGeometryMismatch) {
            try RenderVolumeMaskData(masks: [data.masks[0], mask([0x11, 0x11], shifted)],
                maximumMaskCount: 2, maximumPackedBytes: 4)
        }
        let tiny = try geometry(origin: .init(x: 1e-100, y: 0, z: 0))
        let masking = try RenderVolumeMasking(data: self.data(tiny), visibilityMaskIndex: 0,
            visibleOutsideMask: false, appearances: [], maximumAppearanceCount: 0)
        #expect(throws: MetalContractError.deviceMaskingNotRepresentable) {
            try MetalVolumeMasking.rows(masking, origin: .init(x: 0, y: 0, z: 0))
        }
        #expect(MetalRefusalRegistry.identity(for: .deviceMaskingNotRepresentable).code == "VOX-MTL-048")
    }

    @Test("GPU masks preserve source exclusion, overlap and original world geometry")
    func gpuParity() async throws {
        let executor = try MetalVolumeExecutor(), ledger = try ledger()
        let red = try color(1, 0, 0, 0.5), blue = try color(0, 0, 1, 0.5)
        for excluded in [false, true] {
            let volume = try volume(excluded: excluded)
            for shifted in [false, true] {
                let data = try data(shifted ? geometry(origin: .init(x: 1, y: 0, z: 0)) : volume.geometry)
                for outside in [false, true] {
                    for visibility in [nil, 0] {
                        for styles in [[], [RenderMaskAppearance(maskIndex: 0, value: red), .init(maskIndex: 1, value: blue)]] {
                            let masking = try RenderVolumeMasking(data: data, visibilityMaskIndex: visibility,
                                visibleOutsideMask: outside, appearances: styles, maximumAppearanceCount: 2)
                            let request = try request(volume, masking: masking)
                            let output = try await executor.execute(request: request, ledger: ledger,
                                reservationIdentity: .init(opaqueIdentity: identity("frame")))
                            let actual = try components(output.result)
                            #expect(actual.count == 16)
                            for y in 0..<2 {
                                for x in 0..<2 {
                                    let expected = try ReferenceVolumeRenderer.integrate(volume: volume,
                                        ray: request.scene.camera.ray(column: x, row: y, viewport: request.viewport),
                                        transferFunction: transfer(), plan: .init(stepLength: 1, referenceLength: 1), masking: masking)
                                    let index = (y * 2 + x) * 4
                                    for (lane, value) in [expected.red, expected.green, expected.blue, expected.opacity].enumerated() {
                                        #expect(abs(actual[index + lane] - value) < 1e-6)
                                    }
                                }
                            }
                            #expect(output.actualAllocatedBytes <= output.accountedResourceBytes)
                            #expect(await ledger.snapshot().activeReservationCount == 0)
                        }
                    }
                }
            }
        }
    }

    @Test("device nearest selection keeps half-open boundaries and increasing ties")
    func gpuBoundaries() async throws {
        let executor = try MetalVolumeExecutor(), ledger = try ledger(), volume = try volume()
        let masking = try RenderVolumeMasking(data: data(volume.geometry), visibilityMaskIndex: 0,
            visibleOutsideMask: false, appearances: [], maximumAppearanceCount: 0)
        for x in [-0.5, -0.5001, Double(Float(0.5).nextDown), 0.5, 1.4999, 1.5] {
            let request = try request(volume, masking: masking, cameraX: x)
            let output = try await executor.execute(request: request, ledger: ledger,
                reservationIdentity: .init(opaqueIdentity: identity("boundary")))
            let actual = try components(output.result)
            // Only the x=0 nearest voxel is selected; scalar support stays unchanged.
            let expected: Double = x >= -0.5 && x < 0.5 ? 1 - pow(0.75, 4) : 0
            #expect(abs(actual[3] - expected) < 1e-6)
        }
    }

    @Test("packing accounts all rows and disables material skips for appearance overrides")
    func packing() async throws {
        let executor = try MetalVolumeExecutor(), volume = try volume(), data = try data(volume.geometry)
        let visibility = try RenderVolumeMasking(data: data, visibilityMaskIndex: 0,
            visibleOutsideMask: false, appearances: [], maximumAppearanceCount: 0)
        let styled = try RenderVolumeMasking(data: data, visibilityMaskIndex: nil, visibleOutsideMask: true,
            appearances: [.init(maskIndex: 0, value: color(1, 0, 0, 0.5))], maximumAppearanceCount: 1)
        let plainRequest = try request(volume), maskedRequest = try request(volume, masking: visibility)
        for (masking, count, flags) in [(nil, 10, Float(0)), (visibility, 16, 8), (styled, 18, 8)] {
            let packed = try await executor.prepareResident(request(volume, masking: masking))
            #expect(packed.vectors.count == count)
            #expect(packed.allocationShape.vectorRowCount == count)
            #expect(packed.vectors[8].w == flags)
        }
        #expect(plainRequest.scene.presentationContentIdentity != maskedRequest.scene.presentationContentIdentity)
        let a = try InteractionRenderState(camera: maskedRequest.scene.camera, viewport: maskedRequest.viewport,
            transferFunction: maskedRequest.scene.transferFunction, masking: visibility)
        let b = try InteractionRenderState(camera: maskedRequest.scene.camera, viewport: maskedRequest.viewport,
            transferFunction: maskedRequest.scene.transferFunction)
        #expect(a.contentIdentity != b.contentIdentity)
        let ranges = try MetalResidentBlockRanges(reservationIdentity: .init(opaqueIdentity: identity("ranges")))
        let packed = try await executor.prepareResident(request(volume, masking: styled), blockRanges: ranges)
        #expect(packed.counts[2].w == 0)
        #expect(!MetalVolumeExecutor.emptySpaceSkipping(packed))
    }

    @Test("one residency owner reuses packed masks and balances typed uses and eviction")
    func residency() async throws {
        let executor = try MetalVolumeExecutor(), ledger = try ledger(), data = try data(volume().geometry)
        let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: identity("owner")), ledger: ledger)
        let before = await residency.snapshot()
        let footprint = try await residency.preflightMaskData(data)
        #expect(await residency.snapshot() == before)
        let handle = try await residency.publishMaskData(data)
        let same = try await residency.publishMaskData(data)
        #expect(same == handle)
        let published = await residency.snapshot()
        #expect(published.residentMaskDataCount == 1 && published.residentScalarFieldCount == 0)
        #expect(published.lifetimePublicationCount == 1 && published.lifetimeReuseCount == 0)
        #expect(published.accountedResidentBytes == footprint.accountedBytes)
        #expect(published.requestedResidentBytes == footprint.requestedBytes)
        let token = try await residency.acquire(handle, expectedDataIdentity: data.contentIdentity,
            expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
        #expect(await residency.snapshot().activeUseCount == 1)
        #expect(await residency.snapshot().lifetimeReuseCount == 1)
        try await residency.release(token)
        _ = try await residency.clear(handle)
        let cleared = await residency.snapshot()
        #expect(cleared.residentMaskDataCount == 0 && cleared.livePhysicalAllocationCount == 0)
        #expect(cleared.lifetimePhysicalAllocationCount == cleared.lifetimePhysicalReleaseCount)
        #expect(!cleared.physicalAllocationAccountingViolation)
        #expect(await ledger.snapshot().activeReservationCount == 0)
        await #expect(throws: MetalContractError.residentVolumeEvicted) {
            try await residency.acquire(handle, expectedDataIdentity: data.contentIdentity,
                expectedDeviceRegistryID: executor.deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
        }
        _ = try await residency.close()
    }

    @Test("resident execution requires matching mask data and releases both uses on every path")
    @MainActor
    func residentExecution() async throws {
        let executor = try MetalVolumeExecutor(), ledger = try ledger(), volume = try volume()
        let data = try data(volume.geometry)
        let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: identity("resident-owner")), ledger: ledger)
        let volumeHandle = try await residency.publish(volume)
        let maskHandle = try await residency.publishMaskData(data)
        let session = try ExecutionSessionIdentity(opaqueIdentity: identity("session"))
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: identity("surface"))
        let target = try MetalLayerPresentationTarget(layer: CAMetalLayer(), surfaceIdentity: surface,
            viewport: .init(columns: 2, rows: 2))
        let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: identity("authority")),
            surfaceIdentity: surface, sessionIdentity: session, capacity: 8)
        for variant in 0..<4 {
            let masking = try RenderVolumeMasking(data: data, visibilityMaskIndex: 0, visibleOutsideMask: false,
                appearances: [.init(maskIndex: 0, value: color(1, Double(variant) / 4, 0, 0.5))], maximumAppearanceCount: 1)
            let base = try request(volume, masking: variant == 1 ? nil : masking)
            let input = try RenderRequest(scene: base.scene, viewport: base.viewport, quality: base.quality,
                outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly)
            let ticket = try await gate.submit(workloadIdentity: input.contentIdentity)
            let run = Task { @MainActor in
                try await executor.executeResidentPresentation(scheduled: .init(ticket: ticket, request: input),
                    residentVolume: volumeHandle, residency: residency, executionGate: gate,
                    presentationAuthority: authority, target: target, ledger: ledger,
                    reservationIdentity: .init(opaqueIdentity: identity("resident-frame")), evidence: .scheduled,
                    residentMaskData: variant == 0 ? nil : maskHandle)
            }
            if variant < 2 {
                await #expect(throws: variant == 0 ? MetalContractError.residentVolumeMissing : .residentVolumeContentMismatch) {
                    try await run.value
                }
            } else {
                let result = try await run.value
                guard case .presented(let observed) = result else { Issue.record("scheduled mask frame was suppressed"); continue }
                #expect(observed.presented.evidence == .scheduled)
                #expect(observed.transientPhysicalAllocationCount == 4)
                #expect(observed.transientPhysicalReleaseCount == 4)
                #expect(observed.residentActualAllocatedBytes == (await residency.snapshot()).actualResidentBytes)
                #expect(!observed.emptySpaceSkipping)
            }
            let state = await residency.snapshot()
            #expect(state.activeUseCount == 0 && state.lifetimePublicationCount == 2)
            #expect(state.livePhysicalAllocationCount == 2 && !state.physicalAllocationAccountingViolation)
            #expect(await ledger.snapshot().activeReservationCount == 2)
        }
        _ = await gate.close()
        target.invalidate()
        _ = try await residency.close()
        #expect(await ledger.snapshot().activeReservationCount == 0)
        let final = await residency.snapshot()
        #expect(final.livePhysicalAllocationCount == 0)
        #expect(final.lifetimePhysicalAllocationCount == final.lifetimePhysicalReleaseCount)
    }

    private func identity(_ name: String) throws -> VoxeliaOpaqueIdentity {
        try VoxeliaOpaqueIdentity(domain: .init("voxelia.tests.volume-mask.v1"), canonicalPayload: Array(name.utf8))
    }
    private func volume(excluded: Bool = false) throws -> NativeScalarVolume {
        try PH03Fixture.volume(dimensions: (2, 2, 4), values: [0] + [UInt8](repeating: 8, count: 15),
            storedValueExclusion: excluded ? .init(inclusiveLowerBound: 0, upperBound: 0) : .none)
    }
    private func geometry(origin: FinitePoint3D) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(dimensions: .init(x: 2, y: 2, z: 4), origin: origin,
            xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded)
    }
    private func mask(_ bytes: [UInt8], _ geometry: VoxelCenterGeometry) throws -> BinaryVoxelMask {
        try BinaryVoxelMask(packedBits: .init(copying: bytes, budget: .init(maximumBytes: bytes.count)),
            geometry: geometry, sourceIdentity: identity("mask"))
    }
    private func data(_ geometry: VoxelCenterGeometry) throws -> RenderVolumeMaskData {
        try RenderVolumeMaskData(masks: [mask([0x11, 0x11], geometry), mask([0x10, 0], geometry)],
            maximumMaskCount: 2, maximumPackedBytes: 4)
    }
    private func color(_ red: Double, _ green: Double, _ blue: Double, _ opacity: Double) throws -> RenderLinearRGBA {
        try RenderLinearRGBA(red: red, green: green, blue: blue, opacity: opacity)
    }
    private func transfer() throws -> ReferenceTransferFunction {
        try PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25), high: (255, 0.25, 0.5, 1, 0.25))
    }
    private func ledger() throws -> BoundedResourceLedger {
        try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: identity("ledger")),
            budget: .init(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
    }
    private func request(_ volume: NativeScalarVolume, masking: RenderVolumeMasking? = nil,
                         cameraX: Double = 0) throws -> RenderRequest {
        let camera = try ParallelRenderCamera(nearPlaneOrigin: .init(x: cameraX, y: 0, z: -0.5),
            columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 4)
        let value = try color(0.25, 0.5, 1, 0.25)
        let transfer = try RenderTransferFunction(controlPoints: [.init(scalar: 0, value: value), .init(scalar: 255, value: value)])
        return try RenderRequest(scene: .init(volume: volume, camera: camera, transferFunction: transfer,
            background: color(0, 0, 0, 0), masking: masking), viewport: .init(columns: 2, rows: 2),
            quality: .init(sampleStepLength: 1, referenceSampleLength: 1, maximumPixelCount: 4,
                maximumSamplesPerRay: 4, maximumTotalSamples: 16), outputProfile: .linearPremultipliedRGBA64,
            outputIntent: .offscreenReadback)
    }
    private func components(_ result: RenderResult) throws -> [Double] {
        guard case .offscreenReadback(let readback) = result.output else { return [] }
        return try stride(from: 0, to: readback.storage.count, by: 8).map { offset in
            var bits: UInt64 = 0
            for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at: offset + byte)) << UInt64(byte * 8) }
            return Double(bitPattern: bits)
        }
    }
}
