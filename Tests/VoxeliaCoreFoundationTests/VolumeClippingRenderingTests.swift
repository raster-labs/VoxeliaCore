// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Foundation
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaInteraction
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage
@testable import VoxeliaMetal

@Suite("Clipping through the existing volume renderer")
struct VolumeClippingRenderingTests {
    @Test("half-space samples keep the full-ray phase and analytical opacity")
    func analyticalCPU() throws {
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 4), values: [8, 8, 8, 8])
        let transfer = try PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25), high: (255, 0.25, 0.5, 1, 0.25))
        for (low, high, samples) in [(0.5, 2.5, 2), (0.1, 0.2, 0), (0.0, 0.0, 1)] {
            let cuts = try RenderVolumeClipping(halfSpaces: [
                HalfSpace3D(point: .init(x: 0, y: 0, z: low), normal: .init(x: 0, y: 0, z: 1),
                            keepsPositive: true, boundaryTolerance: 0),
                HalfSpace3D(point: .init(x: 0, y: 0, z: high), normal: .init(x: 0, y: 0, z: 1),
                            keepsPositive: false, boundaryTolerance: 0)])
            let pixel = try ReferenceVolumeRenderer.integrate(volume: volume,
                ray: PH03Fixture.ray(x: 0, y: 0, length: 4), transferFunction: transfer,
                plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1), clipping: cuts)
            #expect(abs(pixel.opacity - (1 - pow(0.75, Double(samples)))) < 1e-12)
        }
        #expect(try volume.calibratedIncludedValue(x: 0, y: 0, z: 0) == 8)
    }

    @Test("packing binds cuts, accounts every row and preserves absent parameters")
    func packingAndIdentity() async throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 2, 4), values: [UInt8](repeating: 8, count: 16))
        let cuts = try clipping(removesInside: false)
        let executor = try MetalVolumeExecutor()
        let plain = try request(volume)
        let cut = try request(volume, clipping: cuts)
        let combined = try request(volume, region: .fullSupport(of: volume.layout.dimensions), clipping: cuts)
        #expect(cut.scene.contentIdentity != plain.scene.contentIdentity)
        #expect(cut.scene.presentationContentIdentity != plain.scene.presentationContentIdentity)
        let a = try InteractionRenderState(camera: cut.scene.camera, viewport: cut.viewport,
            transferFunction: cut.scene.transferFunction, clipping: cuts)
        let b = try InteractionRenderState(camera: cut.scene.camera, viewport: cut.viewport,
            transferFunction: cut.scene.transferFunction)
        #expect(a.contentIdentity != b.contentIdentity && a.clipping == cuts)
        for (input, count, flags) in [(plain, 10, Float(0)), (cut, 20, 4), (combined, 22, 6)] {
            let packed = try await executor.prepareResident(input)
            #expect(packed.vectors.count == count)
            #expect(packed.allocationShape.vectorRowCount == count)
            #expect(packed.vectors[8].w == flags)
        }
        let shifted = try MetalVolumeClipping.rows(cuts, origin: .init(x: 10, y: 20, z: 30))
        #expect(shifted[1] == SIMD4<Float>(-10, -20, -29.5, 0))
        #expect(shifted[3] == SIMD4<Float>(-10, -20, -30, 4))
    }

    @Test("device admission refuses collapsed polygons and nonrepresentable tolerance")
    func devicePrecision() throws {
        let points = try [(1.0, 0.0), (1.nextUp, 0), (1.nextUp, 1), (1, 1)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        let cut = try RenderVolumeClipping(prisms: [PolygonalPrism3D(frame: frame(),
            polygon: SimplePolygon2D(vertices: points, maximumVertexCount: 4, boundaryTolerance: 0), removesInside: false)])
        #expect(throws: MetalContractError.deviceClippingNotRepresentable) {
            try MetalVolumeClipping.rows(cut, origin: .init(x: 0, y: 0, z: 0))
        }
        let tiny = try RenderVolumeClipping(halfSpaces: [HalfSpace3D(point: .init(x: 0, y: 0, z: 0),
            normal: .init(x: 1, y: 0, z: 0), keepsPositive: true, boundaryTolerance: Double.leastNonzeroMagnitude)])
        #expect(throws: MetalContractError.deviceClippingNotRepresentable) {
            try MetalVolumeClipping.rows(tiny, origin: .init(x: 0, y: 0, z: 0))
        }
        // A boundary must not become zero through underflow or device subnormal
        // handling: a ray exactly at zero would then change retained side.
        for boundary in [1e-100, Double(Float.leastNonzeroMagnitude) * 10] {
            let underflow = try RenderVolumeClipping(halfSpaces: [HalfSpace3D(point: .init(x: 0, y: 0, z: boundary),
                normal: .init(x: 0, y: 0, z: 1), keepsPositive: true, boundaryTolerance: 0)])
            #expect(throws: MetalContractError.deviceClippingNotRepresentable) {
                try MetalVolumeClipping.rows(underflow, origin: .init(x: 0, y: 0, z: 0))
            }
        }
        #expect(MetalRefusalRegistry.identity(for: .deviceClippingNotRepresentable).code == "VOX-MTL-047")
    }

    @Test("GPU planes and keep/remove prisms agree with CPU, crop, exclusion and lighting")
    func gpuParity() async throws {
        let executor = try MetalVolumeExecutor()
        let ledger = BoundedResourceLedger(ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity:
            VoxeliaOpaqueIdentity(domain: VoxeliaDigestDomain("voxelia.tests.clipping-ledger.v1"), canonicalPayload: [1])),
            budget: try ResourceBudget(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        for excluded in [false, true] {
            let volume = try PH03Fixture.volume(dimensions: (2, 2, 4),
                values: [0] + [UInt8](repeating: 8, count: 15), storedValueExclusion: excluded
                    ? ScalarStoredValueExclusion(inclusiveLowerBound: 0, upperBound: 0) : .none)
            for removesInside in [false, true] {
                let cuts = try clipping(removesInside: removesInside)
                for lighting in [RenderVolumeLighting.none, .physicalGradientHeadlight] {
                    for cropped in [false, true] {
                        let region = try cropped ? VoxelRegion3D(dimensions: volume.layout.dimensions,
                            minimum: .init(x: -0.5, y: -0.5, z: 0.5), maximum: .init(x: 1.5, y: 1.5, z: 2.5)) : nil
                        let request = try request(volume, region: region, clipping: cuts, lighting: lighting)
                        let result = try await executor.execute(request: request, ledger: ledger, reservationIdentity:
                            ResourceReservationIdentity(opaqueIdentity: VoxeliaOpaqueIdentity(
                                domain: VoxeliaDigestDomain("voxelia.tests.clipping-reservation.v1"), canonicalPayload: [1])))
                        let actual = try components(result.result)
                        var expected: [Double] = []
                        for y in 0..<2 {
                            for x in 0..<2 {
                                let pixel = try ReferenceVolumeRenderer.integrate(volume: volume,
                                    ray: request.scene.camera.ray(column: x, row: y, viewport: request.viewport),
                                    transferFunction: PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25), high: (255, 0.25, 0.5, 1, 0.25)),
                                    plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1),
                                    headlight: lighting == .none ? nil : ReferenceHeadlightPlan(gradientConfidenceRamp: 0, gradientStencilRadius: 1),
                                    region: region, clipping: cuts)
                                expected += [pixel.red, pixel.green, pixel.blue, pixel.opacity]
                            }
                        }
                        #expect(actual.count == 16)
                        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.00001 })
                        // x=0 is a closed polygon edge; x=1 is outside. Keep and
                        // remove must be complementary even on the exact edge.
                        #expect(actual[removesInside ? 3 : 7] == 0)
                        #expect(actual[removesInside ? 7 : 3] > 0)
                        #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
                        #expect(await ledger.snapshot().activeReservationCount == 0)
                    }
                }
            }
        }
    }

    @Test("concave world-fixed cuts preserve winding, translation and selection after camera rotation")
    func rotatedGPU() async throws {
        let volume = try PH03Fixture.volume(dimensions: VolumeDimensions(x: 2, y: 2, z: 4),
            values: [UInt8](repeating: 8, count: 16), origin: .init(x: 10, y: 20, z: 30),
            spacing: .init(x: 2, y: 3, z: 1))
        let origin = try FinitePoint3D(x: 10, y: 20, z: 29.5)
        let original = try ParallelRenderCamera(nearPlaneOrigin: origin,
            columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 2, rowSpacing: 3, depth: 4)
        let rotated = try ParallelRenderCamera(nearPlaneOrigin: .init(x: 12, y: 20, z: 29.5),
            columnDirection: .init(x: 0, y: 1, z: 0), rowDirection: .init(x: -1, y: 0, z: 0),
            viewDirection: .init(x: 0, y: 0, z: 1), columnSpacing: 3, rowSpacing: 2, depth: 4)
        let vertices = try [(-0.5, -0.5), (1.5, -0.5), (1.5, 0.5), (0.5, 0.5), (0.5, 1.5), (-0.5, 1.5)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        let executor = try MetalVolumeExecutor()
        let ledger = BoundedResourceLedger(ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity:
            VoxeliaOpaqueIdentity(domain: VoxeliaDigestDomain("voxelia.tests.clipping-rotation.v1"), canonicalPayload: [1])),
            budget: try ResourceBudget(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        for ring in [vertices, Array(vertices.reversed())] {
            let prism = try original.polygonalPrism(rasterVertices: ring, maximumVertexCount: 6,
                                                   removesInside: false, boundaryTolerance: 0)
            let cuts = try RenderVolumeClipping(prisms: [prism])
            for (camera, excludedPixel) in [(original, 3), (rotated, 1)] {
                for selection in [nil, try RenderVolumeClipping(), cuts] {
                    let input = try request(volume, clipping: selection, cameraOverride: camera)
                    let output = try await executor.execute(request: input, ledger: ledger, reservationIdentity:
                        ResourceReservationIdentity(opaqueIdentity: VoxeliaOpaqueIdentity(
                            domain: VoxeliaDigestDomain("voxelia.tests.clipping-rotation-frame.v1"), canonicalPayload: [1])))
                    let actual = try components(output.result)
                    #expect(actual.count == 16)
                    for pixel in 0..<4 {
                        let expected: Double = selection == cuts && pixel == excludedPixel ? 0 : 1 - pow(0.75, 4)
                        #expect(abs(actual[4 * pixel + 3] - expected) < 1e-6)
                    }
                    #expect(await ledger.snapshot().activeReservationCount == 0)
                }
            }
        }
    }

    private func frame() throws -> CartesianFrame3D {
        try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }

    private func clipping(removesInside: Bool) throws -> RenderVolumeClipping {
        try RenderVolumeClipping(halfSpaces: [HalfSpace3D(point: .init(x: 0, y: 0, z: 0.5),
            normal: .init(x: 0, y: 0, z: 1), keepsPositive: true, boundaryTolerance: 0)],
            prisms: [PolygonalPrism3D(frame: frame(), polygon: SimplePolygon2D(vertices: [
                .init(x: 0, y: -0.5), .init(x: 0.5, y: -0.5), .init(x: 0.5, y: 1.5), .init(x: 0, y: 1.5)],
                maximumVertexCount: 4, boundaryTolerance: 0), removesInside: removesInside)])
    }

    private func request(_ volume: NativeScalarVolume, region: VoxelRegion3D? = nil, clipping: RenderVolumeClipping? = nil,
                         lighting: RenderVolumeLighting = .none, cameraOverride: ParallelRenderCamera? = nil) throws -> RenderRequest {
        let camera = try cameraOverride ?? ParallelRenderCamera(nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0), rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 4)
        let color = try RenderLinearRGBA(red: 0.25, green: 0.5, blue: 1, opacity: 0.25)
        let transfer = try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(scalar: 0, value: color), RenderTransferControlPoint(scalar: 255, value: color)])
        return try RenderRequest(scene: RenderScene(volume: volume, camera: camera, transferFunction: transfer,
            background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0), lighting: lighting, region: region, clipping: clipping),
            viewport: RenderViewport(columns: 2, rows: 2), quality: RenderQualityCommitment(sampleStepLength: 1,
                referenceSampleLength: 1, maximumPixelCount: 4, maximumSamplesPerRay: 4, maximumTotalSamples: 16),
            outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback)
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
