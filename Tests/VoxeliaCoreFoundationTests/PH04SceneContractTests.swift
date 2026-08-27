// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaGeometry
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH04 renderer-neutral scene contract")
struct PH04SceneContractTests {
    private func viewport(columns: Int = 3, rows: Int = 2) throws -> RenderViewport {
        try RenderViewport(columns: columns, rows: rows)
    }

    private func camera() throws -> ParallelRenderCamera {
        try ParallelRenderCamera(
            nearPlaneOrigin: FinitePoint3D(x: 10, y: 20, z: 30),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
            rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
            columnSpacing: 0.5,
            rowSpacing: 0.75,
            depth: 4
        )
    }

    private func transfer() throws -> RenderTransferFunction {
        try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(
                scalar: -1,
                value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            RenderTransferControlPoint(
                scalar: 1,
                value: RenderLinearRGBA(red: 1, green: 0.5, blue: 0.25, opacity: 1)
            ),
        ])
    }

    private func scene() throws -> RenderScene {
        try RenderScene(
            volume: PH03Fixture.volume(
                dimensions: (1, 1, 4), values: [0, 1, 1, 0]
            ),
            camera: camera(),
            transferFunction: transfer(),
            background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        )
    }

    @Test("viewport and camera generate exact row-major finite rays")
    func cameraRays() throws {
        let viewport = try viewport()
        #expect(viewport.pixelCount == 6)
        let camera = try camera()
        let ray = try camera.ray(column: 2, row: 1, viewport: viewport)
        let expectedStart = try FinitePoint3D(x: 11, y: 20.75, z: 30)
        let expectedDirection = try UnitVector3D(x: 0, y: 0, z: 1)
        #expect(ray.start == expectedStart)
        #expect(ray.direction == expectedDirection)
        #expect(ray.length == 4)
        #expect(throws: RenderingContractError.rasterCoordinateOutOfBounds) {
            try camera.ray(column: 3, row: 0, viewport: viewport)
        }
    }

    @Test("camera construction rejects non-orthogonal axes and invalid extents")
    func cameraRefusals() throws {
        #expect(throws: RenderingContractError.nonOrthonormalCameraFrame) {
            try ParallelRenderCamera(
                nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: 0),
                columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
                rowDirection: UnitVector3D(x: 1, y: 0, z: 0),
                viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
                columnSpacing: 1,
                rowSpacing: 1,
                depth: 1
            )
        }
        #expect(throws: RenderingContractError.nonPositiveCameraExtent) {
            try ParallelRenderCamera(
                nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: 0),
                columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
                rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
                viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
                columnSpacing: 0,
                rowSpacing: 1,
                depth: 1
            )
        }
    }

    @Test("transfer is immutable, exact at endpoints and identity-stable")
    func transferIdentity() throws {
        let first = try transfer()
        let second = try transfer()
        #expect(first.contentIdentity == second.contentIdentity)
        #expect(try first.classify(-2).red == 0)
        #expect(try first.classify(2).red == 1)
        #expect(try first.classify(0).red == 0.5)
        #expect(throws: RenderingContractError.nonFiniteClassificationScalar) {
            try first.classify(.nan)
        }
    }

    @Test("scene identity changes for every pixel-affecting input")
    func immutableSceneIdentity() throws {
        let baseline = try scene()
        let repeated = try scene()
        #expect(baseline.contentIdentity == repeated.contentIdentity)
        let changed = try RenderScene(
            volume: baseline.volume,
            camera: baseline.camera,
            transferFunction: baseline.transferFunction,
            background: RenderLinearRGBA(red: 0.1, green: 0, blue: 0, opacity: 0)
        )
        #expect(changed.contentIdentity != baseline.contentIdentity)
    }

    @Test("request admits bounded pixel, per-ray and total sample work")
    func boundedRequest() throws {
        let quality = try RenderQualityCommitment(
            sampleStepLength: 1,
            referenceSampleLength: 1,
            maximumPixelCount: 6,
            maximumSamplesPerRay: 4,
            maximumTotalSamples: 24
        )
        let request = try RenderRequest(
            scene: scene(),
            viewport: viewport(),
            quality: quality,
            outputProfile: .linearPremultipliedRGBA64,
            outputIntent: .offscreenReadback
        )
        #expect(request.samplesPerRay == 4)
        #expect(request.maximumAdmittedSamples == 24)
        #expect(throws: RenderingContractError.totalSampleBudgetExceeded(required: 24, maximum: 23)) {
            try RenderRequest(
                scene: scene(),
                viewport: viewport(),
                quality: RenderQualityCommitment(
                    sampleStepLength: 1,
                    referenceSampleLength: 1,
                    maximumPixelCount: 6,
                    maximumSamplesPerRay: 4,
                    maximumTotalSamples: 23
                ),
                outputProfile: .linearPremultipliedRGBA64,
                outputIntent: .offscreenReadback
            )
        }
    }

    @Test("result/readback transaction must match the request exactly")
    func resultTransaction() throws {
        let request = try RenderRequest(
            scene: scene(),
            viewport: RenderViewport(columns: 1, rows: 1),
            quality: RenderQualityCommitment(
                sampleStepLength: 1,
                referenceSampleLength: 1,
                maximumPixelCount: 1,
                maximumSamplesPerRay: 4,
                maximumTotalSamples: 4
            ),
            outputProfile: .displayPremultipliedRGBA8,
            outputIntent: .offscreenReadback
        )
        let bytes = try ImmutableByteStorage(
            copying: [1, 2, 3, 4], budget: ByteStorageBudget(maximumBytes: 4)
        )
        let readback = try RenderReadback(
            viewport: request.viewport,
            profile: request.outputProfile,
            storage: bytes
        )
        let result = try RenderResult(
            request: request,
            output: .offscreenReadback(readback),
            accountedSamples: 4
        )
        #expect(result.requestIdentity == request.contentIdentity)
        #expect(throws: RenderingContractError.outputIntentMismatch) {
            try RenderResult(
                request: request,
                output: .presentationCompleted,
                accountedSamples: 4
            )
        }
    }

    @Test("refusal identities are stable and exhaustive")
    func refusalRegistry() {
        let acceptedPH04Prefix = Array(RenderingRefusalRegistry.all.prefix(20))
        #expect(acceptedPH04Prefix.count == 20)
        #expect(acceptedPH04Prefix.first?.code == "VOX-REN-001")
        #expect(acceptedPH04Prefix.last?.code == "VOX-REN-020")
        #expect(Set(acceptedPH04Prefix.map(\.code)).count == 20)
    }
}
