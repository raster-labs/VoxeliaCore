// SPDX-License-Identifier: MIT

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

@Suite("Generic voxel-region selection and projection")
struct VoxelRegionTests {
    @Test("closed support bounds include singleton cells and reject empty or foreign ranges")
    func bounds() throws {
        let dimensions = try VolumeDimensions(x: 1, y: 2, z: 4)
        let full = try VoxelRegion3D.fullSupport(of: dimensions)
        #expect(full.minimum == (try FinitePoint3D(x: -0.5, y: -0.5, z: -0.5)))
        #expect(full.maximum == (try FinitePoint3D(x: 0.5, y: 1.5, z: 3.5)))
        #expect(full.contains(full.minimum) && full.contains(full.maximum))
        #expect(!full.contains(try FinitePoint3D(x: 0.5.nextUp, y: 0, z: 0)))
        for (low, high) in [(-0.6, 0.5), (-0.5, 0.6), (0.2, 0.2), (0.4, 0.1)] {
            #expect(throws: VoxelRegionError.invalidBounds) {
                try VoxelRegion3D(dimensions: dimensions, minimum: FinitePoint3D(x: low, y: 0, z: 0),
                                  maximum: FinitePoint3D(x: high, y: 1, z: 1))
            }
        }
        #expect(throws: VoxelRegionError.dimensionsMismatch) {
            try full.requireDimensions(VolumeDimensions(x: 2, y: 2, z: 4))
        }
    }

    @Test("selection preserves the original ray sample lattice and independent opacity equation")
    func cpuSelection() throws {
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 4), values: [8, 8, 8, 8])
        let region = try VoxelRegion3D(dimensions: volume.layout.dimensions,
            minimum: FinitePoint3D(x: -0.5, y: -0.5, z: 0.5),
            maximum: FinitePoint3D(x: 0.5, y: 0.5, z: 2.5))
        let thin = try VoxelRegion3D(dimensions: volume.layout.dimensions,
            minimum: FinitePoint3D(x: -0.5, y: -0.5, z: 0.1),
            maximum: FinitePoint3D(x: 0.5, y: 0.5, z: 0.2))
        let transfer = try PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25), high: (255, 0.25, 0.5, 1, 0.25))
        let ray = try PH03Fixture.ray(x: 0, y: 0, length: 4)
        let plan = try ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        let cropped = try ReferenceVolumeRenderer.integrate(volume: volume, ray: ray,
            transferFunction: transfer, plan: plan, region: region)
        #expect(abs(cropped.opacity - (1 - pow(0.75, 2))) < 1e-12)
        #expect(abs(cropped.blue - cropped.opacity) < 1e-12)
        #expect(abs(cropped.red - 0.25 * cropped.opacity) < 1e-12)
        #expect(try ReferenceVolumeRenderer.integrate(volume: volume, ray: ray,
            transferFunction: transfer, plan: plan, region: thin).opacity == 0)
        let original = try ReferenceVolumeRenderer.integrate(volume: volume, ray: ray,
            transferFunction: transfer, plan: plan)
        let full = try ReferenceVolumeRenderer.integrate(volume: volume, ray: ray,
            transferFunction: transfer, plan: plan, region: .fullSupport(of: volume.layout.dimensions))
        #expect(original == full)
        #expect(abs(original.opacity - (1 - pow(0.75, 4))) < 1e-12)
        #expect(try volume.calibratedIncludedValue(x: 0, y: 0, z: 0) == 8)
    }

    @Test("projection preserves anisotropic and reflected grid geometry; hidden axes do not invent motion")
    func projection() throws {
        let dimensions = try VolumeDimensions(x: 2, y: 3, z: 4)
        let geometry = try VoxelCenterGeometry(dimensions: dimensions,
            origin: FinitePoint3D(x: 10, y: 20, z: 30),
            xDirection: UnitVector3D(x: -1, y: 0, z: 0),
            yDirection: UnitVector3D(x: 0, y: 1, z: 0),
            zDirection: UnitVector3D(x: 0, y: 0, z: 1),
            spacing: VoxelSpacing3D(x: 2, y: 3, z: 5), requiring: .leftHanded)
        let camera = try ParallelRenderCamera(nearPlaneOrigin: FinitePoint3D(x: 8, y: 17, z: 0),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0), rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1), columnSpacing: 0.5, rowSpacing: 1.5, depth: 60)
        let region = try VoxelRegion3D.fullSupport(of: dimensions)
        let projected = try VoxelRegionProjection(region: region, geometry: geometry, camera: camera)
        #expect(projected.corners.count == 8 && projected.faces.count == 6)
        #expect(projected.corners[0] == (try FinitePoint2D(x: 6, y: 1)))
        #expect(projected.corners[7] == (try FinitePoint2D(x: -2, y: 7)))
        for face in projected.faces {
            if face.face.axis == 2 {
                #expect(try face.voxelDelta(rasterColumns: 2, rasterRows: 3, minimumSquaredProjection: 0) == nil)
            } else {
                let projectedDelta = try face.voxelDelta(rasterColumns: 8, rasterRows: 6, minimumSquaredProjection: 0)
                let displacement = try #require(projectedDelta)
                #expect(displacement == (face.face.axis == 0 ? -2 : 3))
            }
        }
    }

    @Test("region belongs to scene and presentation identity while absent selection preserves the prior contract")
    func sceneIdentity() async throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 2, 4), values: [UInt8](repeating: 8, count: 16))
        let full = try VoxelRegion3D.fullSupport(of: volume.layout.dimensions)
        for lighting in [RenderVolumeLighting.none, .physicalGradientHeadlight] {
            let plain = try request(volume, region: nil, lighting: lighting)
            let selected = try request(volume, region: full, lighting: lighting)
            #expect(plain.scene.volume == selected.scene.volume)
            #expect(plain.scene.contentIdentity != selected.scene.contentIdentity)
            #expect(plain.scene.presentationContentIdentity != selected.scene.presentationContentIdentity)
            #expect(selected.scene.region == full)
            let encoded = try await MetalVolumeExecutor().prepareResident(selected)
            #expect(encoded.vectors.count == 12)
            #expect(encoded.allocationShape.vectorRowCount == 12)
            #expect(encoded.vectors[8].w == 2)
            #expect(encoded.vectors[10] == SIMD4<Float>(-0.5, -0.5, -0.5, 0))
            #expect(encoded.vectors[11] == SIMD4<Float>(1.5, 1.5, 3.5, 0))
            #expect(try await MetalVolumeExecutor().prepareResident(plain).vectors.count == 10)
        }
        #expect(throws: VoxelRegionError.dimensionsMismatch) {
            try request(volume, region: .fullSupport(of: VolumeDimensions(x: 1, y: 2, z: 4)))
        }
    }

    @Test("device conversion refuses a collapsed crop before resident frame preparation")
    func deviceBounds() async throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 2, 4), values: [UInt8](repeating: 8, count: 16))
        let region = try VoxelRegion3D(dimensions: volume.layout.dimensions,
            minimum: FinitePoint3D(x: 1, y: 0, z: 0), maximum: FinitePoint3D(x: 1.nextUp, y: 1, z: 1))
        await #expect(throws: MetalContractError.deviceRegionNotRepresentable) {
            try await MetalVolumeExecutor().prepareResident(request(volume, region: region))
        }
        #expect(MetalRefusalRegistry.identity(for: .deviceRegionNotRepresentable).code == "VOX-MTL-046")
    }

    @Test("actual GPU cropping matches independent CPU composition with exclusion and lighting flags")
    func gpuParity() async throws {
        let executor = try MetalVolumeExecutor()
        let ledger = BoundedResourceLedger(ledgerIdentity: try ResourceLedgerIdentity(opaqueIdentity:
            VoxeliaOpaqueIdentity(domain: VoxeliaDigestDomain("voxelia.tests.region-ledger.v1"), canonicalPayload: [1])),
            budget: try ResourceBudget(maximumResidentBytes: 16 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        for excluded in [false, true] {
            let volume = try PH03Fixture.volume(dimensions: (2, 2, 4),
                values: [0] + [UInt8](repeating: 8, count: 15), storedValueExclusion: excluded
                    ? ScalarStoredValueExclusion(inclusiveLowerBound: 0, upperBound: 0) : .none)
            let crop = try VoxelRegion3D(dimensions: volume.layout.dimensions,
                minimum: FinitePoint3D(x: 0.5, y: -0.5, z: 0.5), maximum: FinitePoint3D(x: 1.5, y: 1.5, z: 2.5))
            for lighting in [RenderVolumeLighting.none, .physicalGradientHeadlight] {
                var uncropped: [Double] = []
                for region in [nil, try VoxelRegion3D.fullSupport(of: volume.layout.dimensions), crop] {
                    let request = try request(volume, region: region, lighting: lighting)
                    let result = try await executor.execute(request: request, ledger: ledger, reservationIdentity:
                        ResourceReservationIdentity(opaqueIdentity: VoxeliaOpaqueIdentity(
                            domain: VoxeliaDigestDomain("voxelia.tests.region-reservation.v1"), canonicalPayload: [1])))
                    let components = try components(result.result)
                    if region == nil { uncropped = components }
                    if region != nil && region != crop { #expect(components == uncropped) }
                    var expected: [Double] = []
                    for y in 0..<2 {
                        for x in 0..<2 {
                            let pixel = try ReferenceVolumeRenderer.integrate(volume: volume,
                                ray: request.scene.camera.ray(column: x, row: y, viewport: request.viewport),
                                transferFunction: PH03Fixture.transfer(low: (0, 0.25, 0.5, 1, 0.25),
                                                                       high: (255, 0.25, 0.5, 1, 0.25)),
                                plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1),
                                headlight: lighting == .none ? nil : ReferenceHeadlightPlan(
                                    gradientConfidenceRamp: 0, gradientStencilRadius: 1), region: region)
                            expected += [pixel.red, pixel.green, pixel.blue, pixel.opacity]
                        }
                    }
                    #expect(zip(components, expected).allSatisfy { abs($0 - $1) < 0.00001 })
                    #expect(components.count == 16)
                    if region == crop { #expect(components[3] == 0 && components[11] == 0) }
                    #expect(result.actualAllocatedBytes <= result.accountedResourceBytes)
                    #expect(await ledger.snapshot().activeReservationCount == 0)
                }
            }
        }
    }

    @Test("interaction state binds the complete crop selection with absent identity compatibility")
    func interactionState() throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 2, 4), values: [UInt8](repeating: 8, count: 16))
        let full = try VoxelRegion3D.fullSupport(of: volume.layout.dimensions)
        let request = try request(volume, region: nil)
        let plain = try InteractionRenderState(camera: request.scene.camera, viewport: request.viewport,
                                              transferFunction: request.scene.transferFunction)
        let selected = try InteractionRenderState(camera: request.scene.camera, viewport: request.viewport,
                                                 transferFunction: request.scene.transferFunction, region: full)
        #expect(selected.region == full)
        #expect(selected.contentIdentity != plain.contentIdentity)
        #expect(plain == (try InteractionRenderState(camera: request.scene.camera, viewport: request.viewport,
                                                    transferFunction: request.scene.transferFunction, region: nil)))
        let policy = try RenderHeadlightPolicy(gradientConfidenceRamp: 0, gradientStencilRadius: 1)
        let scene = try RenderScene(volume: volume, camera: request.scene.camera,
            transferFunction: request.scene.transferFunction, background: request.scene.background,
            lighting: .physicalGradientHeadlight, headlightPolicy: policy, region: full)
        let unselected = try RenderScene(volume: volume, camera: request.scene.camera,
            transferFunction: request.scene.transferFunction, background: request.scene.background,
            lighting: .physicalGradientHeadlight, headlightPolicy: policy)
        #expect(scene.region == full)
        #expect(scene.presentationContentIdentity != unselected.presentationContentIdentity)
    }

    private func request(_ volume: NativeScalarVolume, region: VoxelRegion3D?,
                         lighting: RenderVolumeLighting = .none) throws -> RenderRequest {
        let camera = try ParallelRenderCamera(nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0), rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1), columnSpacing: 1, rowSpacing: 1, depth: 4)
        let color = try RenderLinearRGBA(red: 0.25, green: 0.5, blue: 1, opacity: 0.25)
        let transfer = try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(scalar: 0, value: color), RenderTransferControlPoint(scalar: 255, value: color)])
        return try RenderRequest(scene: RenderScene(volume: volume, camera: camera, transferFunction: transfer,
            background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0), lighting: lighting, region: region),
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
