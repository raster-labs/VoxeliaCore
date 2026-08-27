// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH04 renderer transaction edge cases")
struct PH04AdditionalContractTests {
    private func camera(depth: Double = 4) throws -> ParallelRenderCamera {
        try ParallelRenderCamera(
            nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: -0.5),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
            rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
            columnSpacing: 1,
            rowSpacing: 1,
            depth: depth
        )
    }

    private func transfer(highRed: Double = 1) throws -> RenderTransferFunction {
        try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(
                scalar: 0,
                value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            RenderTransferControlPoint(
                scalar: 255,
                value: RenderLinearRGBA(
                    red: highRed, green: 0.5, blue: 0.25, opacity: 1
                )
            ),
        ])
    }

    private func scene(
        depth: Double = 4,
        highRed: Double = 1
    ) throws -> RenderScene {
        try RenderScene(
            volume: PH03Fixture.volume(
                dimensions: (1, 1, 4), values: [0, 64, 128, 255]
            ),
            camera: camera(depth: depth),
            transferFunction: transfer(highRed: highRed),
            background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 1)
        )
    }

    private func quality(
        pixels: UInt64 = 4,
        samples: UInt64 = 4,
        total: UInt64 = 16
    ) throws -> RenderQualityCommitment {
        try RenderQualityCommitment(
            sampleStepLength: 1,
            referenceSampleLength: 1,
            maximumPixelCount: pixels,
            maximumSamplesPerRay: samples,
            maximumTotalSamples: total
        )
    }

    private func request(
        viewport: RenderViewport? = nil,
        profile: RenderOutputProfile = .displayPremultipliedRGBA8,
        intent: RenderOutputIntent = .offscreenReadback
    ) throws -> RenderRequest {
        try RenderRequest(
            scene: scene(),
            viewport: viewport ?? RenderViewport(columns: 2, rows: 2),
            quality: quality(),
            outputProfile: profile,
            outputIntent: intent
        )
    }

    private func storage(count: Int) throws -> ImmutableByteStorage {
        try ImmutableByteStorage(
            copying: [UInt8](repeating: 0, count: count),
            budget: ByteStorageBudget(maximumBytes: count)
        )
    }

    @Test("viewport refuses zero and overflowing dimensions")
    func viewportRefusals() {
        #expect(throws: RenderingContractError.invalidViewportDimensions(columns: 0, rows: 1)) {
            try RenderViewport(columns: 0, rows: 1)
        }
        #expect(throws: RenderingContractError.viewportPixelCountOverflow) {
            try RenderViewport(columns: Int.max, rows: 2)
        }
    }

    @Test("camera and transfer identities are deterministic")
    func deterministicIdentities() throws {
        let firstCamera = try camera()
        let secondCamera = try camera()
        let firstTransfer = try transfer()
        let secondTransfer = try transfer()
        #expect(firstCamera.contentIdentity == secondCamera.contentIdentity)
        #expect(firstTransfer.contentIdentity == secondTransfer.contentIdentity)
        #expect(firstCamera.contentIdentity.hex.count == 64)
        #expect(firstTransfer.contentIdentity.hex.count == 64)
    }

    @Test("transfer construction refuses malformed control points")
    func transferRefusals() throws {
        let black = try RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        #expect(throws: RenderingContractError.tooFewTransferControlPoints(observed: 1)) {
            try RenderTransferFunction(controlPoints: [
                RenderTransferControlPoint(scalar: 0, value: black)
            ])
        }
        #expect(throws: RenderingContractError.nonFiniteTransferControlPoint(index: 1)) {
            try RenderTransferFunction(controlPoints: [
                RenderTransferControlPoint(scalar: 0, value: black),
                RenderTransferControlPoint(scalar: .infinity, value: black),
            ])
        }
        #expect(throws: RenderingContractError.transferScalarsNotStrictlyIncreasing(index: 1)) {
            try RenderTransferFunction(controlPoints: [
                RenderTransferControlPoint(scalar: 1, value: black),
                RenderTransferControlPoint(scalar: 1, value: black),
            ])
        }
        #expect(throws: RenderingContractError.transferChannelOutOfRange(index: 0)) {
            try RenderLinearRGBA(red: 2, green: 0, blue: 0, opacity: 0)
        }
    }

    @Test("scene identity mutation matrix covers volume, camera and transfer")
    func sceneIdentityMutationMatrix() throws {
        let baseline = try scene()
        let cameraChanged = try RenderScene(
            volume: baseline.volume,
            camera: camera(depth: 3),
            transferFunction: baseline.transferFunction,
            background: baseline.background
        )
        let transferChanged = try scene(highRed: 0.9)
        let volumeChanged = try RenderScene(
            volume: PH03Fixture.volume(
                dimensions: (1, 1, 4), values: [0, 64, 127, 255]
            ),
            camera: baseline.camera,
            transferFunction: baseline.transferFunction,
            background: baseline.background
        )
        #expect(cameraChanged.contentIdentity != baseline.contentIdentity)
        #expect(transferChanged.contentIdentity != baseline.contentIdentity)
        #expect(volumeChanged.contentIdentity != baseline.contentIdentity)
    }

    @Test("quality and all three request work ceilings fail closed")
    func requestBudgetRefusals() throws {
        #expect(throws: RenderingContractError.invalidQualityCommitment) {
            try RenderQualityCommitment(
                sampleStepLength: 0,
                referenceSampleLength: 1,
                maximumPixelCount: 1,
                maximumSamplesPerRay: 1,
                maximumTotalSamples: 1
            )
        }
        #expect(throws: RenderingContractError.pixelBudgetExceeded(required: 4, maximum: 3)) {
            try RenderRequest(
                scene: scene(),
                viewport: RenderViewport(columns: 2, rows: 2),
                quality: quality(pixels: 3),
                outputProfile: .displayPremultipliedRGBA8,
                outputIntent: .presentationOnly
            )
        }
        #expect(throws: RenderingContractError.samplesPerRayExceeded(required: 4, maximum: 3)) {
            try RenderRequest(
                scene: scene(),
                viewport: RenderViewport(columns: 1, rows: 1),
                quality: quality(samples: 3),
                outputProfile: .displayPremultipliedRGBA8,
                outputIntent: .presentationOnly
            )
        }
        #expect(throws: RenderingContractError.totalSampleBudgetExceeded(required: 16, maximum: 15)) {
            try RenderRequest(
                scene: scene(),
                viewport: RenderViewport(columns: 2, rows: 2),
                quality: quality(total: 15),
                outputProfile: .displayPremultipliedRGBA8,
                outputIntent: .presentationOnly
            )
        }
    }

    @Test("output profiles state color and byte semantics without a backend")
    func outputProfiles() {
        #expect(RenderOutputProfile.displayPremultipliedRGBA8.bytesPerPixel == 4)
        #expect(RenderOutputProfile.displayPremultipliedRGBA8.colorEncoding == .iecSRGB)
        #expect(RenderOutputProfile.linearPremultipliedRGBA64.bytesPerPixel == 32)
        #expect(RenderOutputProfile.linearPremultipliedRGBA64.colorEncoding == .linearSRGB)
    }

    @Test("readback construction and result matching are transactional")
    func readbackAndResultRefusals() throws {
        let base = try request()
        #expect(throws: RenderingContractError.readbackByteCountMismatch(expected: 16, actual: 15)) {
            try RenderReadback(
                viewport: base.viewport,
                profile: base.outputProfile,
                storage: storage(count: 15)
            )
        }
        let wrongViewport = try RenderViewport(columns: 1, rows: 1)
        let wrongViewportReadback = try RenderReadback(
            viewport: wrongViewport,
            profile: base.outputProfile,
            storage: storage(count: 4)
        )
        #expect(throws: RenderingContractError.readbackViewportMismatch) {
            try RenderResult(
                request: base,
                output: .offscreenReadback(wrongViewportReadback),
                accountedSamples: 1
            )
        }
        let wrongProfile = RenderOutputProfile.linearPremultipliedRGBA64
        let wrongProfileReadback = try RenderReadback(
            viewport: base.viewport,
            profile: wrongProfile,
            storage: storage(count: 128)
        )
        #expect(throws: RenderingContractError.readbackProfileMismatch) {
            try RenderResult(
                request: base,
                output: .offscreenReadback(wrongProfileReadback),
                accountedSamples: 1
            )
        }
        let correct = try RenderReadback(
            viewport: base.viewport,
            profile: base.outputProfile,
            storage: storage(count: 16)
        )
        #expect(throws: RenderingContractError.accountedSamplesExceeded(required: 17, maximum: 16)) {
            try RenderResult(
                request: base,
                output: .offscreenReadback(correct),
                accountedSamples: 17
            )
        }
    }

    @Test("all three output intents require their exact result shape")
    func intentMatrix() throws {
        let viewport = try RenderViewport(columns: 2, rows: 2)
        let bytes = try storage(count: 16)
        let readback = try RenderReadback(
            viewport: viewport,
            profile: .displayPremultipliedRGBA8,
            storage: bytes
        )
        let presentation = try request(viewport: viewport, intent: .presentationOnly)
        let offscreen = try request(viewport: viewport, intent: .offscreenReadback)
        let both = try request(viewport: viewport, intent: .presentationAndReadback)
        #expect(try RenderResult(
            request: presentation,
            output: .presentationCompleted,
            accountedSamples: 16
        ).output == .presentationCompleted)
        #expect(try RenderResult(
            request: offscreen,
            output: .offscreenReadback(readback),
            accountedSamples: 16
        ).requestIdentity == offscreen.contentIdentity)
        #expect(try RenderResult(
            request: both,
            output: .presentationAndReadback(readback),
            accountedSamples: 16
        ).requestIdentity == both.contentIdentity)
        #expect(presentation.contentIdentity != offscreen.contentIdentity)
        #expect(offscreen.contentIdentity != both.contentIdentity)
    }
}
