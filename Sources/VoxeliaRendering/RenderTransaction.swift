// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaStorage

public struct RenderQualityCommitment: Hashable, Sendable {
    /// Largest presentation reconstruction radius a commitment may carry, in
    /// ray-raster pixels.
    public static let maximumPresentationReconstructionRadius = 4

    public let sampleStepLength: Double
    public let referenceSampleLength: Double
    public let maximumPixelCount: UInt64
    public let maximumSamplesPerRay: UInt64
    public let maximumTotalSamples: UInt64
    /// Radius, in ray-raster pixels, of the edge-clamped box average the
    /// presentation pass applies while it maps the ray raster onto the
    /// drawable. Zero, the historical value, presents every ray unchanged.
    /// The reconstruction exists only at presentation: a request that reads
    /// its output back never carries one.
    public let presentationReconstructionRadius: Int
    /// Share, in [0, 1), of the previously presented raster that the
    /// presentation pass blends into the current one and retains as history
    /// for the next frame. Zero, the historical value, presents every frame
    /// independently. Like the radius it exists only at presentation.
    public let presentationHistoryWeight: Double
    public let contentIdentity: VoxeliaDigest

    public init(
        sampleStepLength: Double,
        referenceSampleLength: Double,
        maximumPixelCount: UInt64,
        maximumSamplesPerRay: UInt64,
        maximumTotalSamples: UInt64
    ) throws {
        try self.init(
            sampleStepLength: sampleStepLength,
            referenceSampleLength: referenceSampleLength,
            maximumPixelCount: maximumPixelCount,
            maximumSamplesPerRay: maximumSamplesPerRay,
            maximumTotalSamples: maximumTotalSamples,
            presentationReconstructionRadius: 0
        )
    }

    public init(
        sampleStepLength: Double,
        referenceSampleLength: Double,
        maximumPixelCount: UInt64,
        maximumSamplesPerRay: UInt64,
        maximumTotalSamples: UInt64,
        presentationReconstructionRadius: Int
    ) throws {
        try self.init(
            sampleStepLength: sampleStepLength,
            referenceSampleLength: referenceSampleLength,
            maximumPixelCount: maximumPixelCount,
            maximumSamplesPerRay: maximumSamplesPerRay,
            maximumTotalSamples: maximumTotalSamples,
            presentationReconstructionRadius: presentationReconstructionRadius,
            presentationHistoryWeight: 0
        )
    }

    public init(
        sampleStepLength: Double,
        referenceSampleLength: Double,
        maximumPixelCount: UInt64,
        maximumSamplesPerRay: UInt64,
        maximumTotalSamples: UInt64,
        presentationReconstructionRadius: Int,
        presentationHistoryWeight: Double
    ) throws {
        guard sampleStepLength.isFinite, referenceSampleLength.isFinite,
              sampleStepLength > 0, referenceSampleLength > 0,
              maximumPixelCount > 0, maximumSamplesPerRay > 0,
              maximumTotalSamples > 0 else {
            throw RenderingContractError.invalidQualityCommitment
        }
        guard presentationReconstructionRadius >= 0,
              presentationReconstructionRadius
                  <= Self.maximumPresentationReconstructionRadius,
              presentationHistoryWeight.isFinite,
              presentationHistoryWeight >= 0,
              presentationHistoryWeight < 1 else {
            throw RenderingContractError.invalidPresentationReconstruction
        }
        self.sampleStepLength = sampleStepLength
        self.referenceSampleLength = referenceSampleLength
        self.maximumPixelCount = maximumPixelCount
        self.maximumSamplesPerRay = maximumSamplesPerRay
        self.maximumTotalSamples = maximumTotalSamples
        self.presentationReconstructionRadius = presentationReconstructionRadius
        self.presentationHistoryWeight = presentationHistoryWeight
        // Every historical commitment identity is preserved byte-for-byte:
        // the v2 domain binds the radius only when one is committed and the
        // v3 domain binds radius and history weight only when a weight is.
        let domain: String
        if presentationHistoryWeight > 0 {
            domain = "voxelia.rendering.quality-commitment.v3"
        } else if presentationReconstructionRadius > 0 {
            domain = "voxelia.rendering.quality-commitment.v2"
        } else {
            domain = "voxelia.rendering.quality-commitment.v1"
        }
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(domain)
        )
        try encoder.append(sampleStepLength)
        try encoder.append(referenceSampleLength)
        encoder.append(maximumPixelCount)
        encoder.append(maximumSamplesPerRay)
        encoder.append(maximumTotalSamples)
        if presentationReconstructionRadius > 0 || presentationHistoryWeight > 0 {
            encoder.append(UInt64(presentationReconstructionRadius))
        }
        if presentationHistoryWeight > 0 {
            try encoder.append(presentationHistoryWeight)
        }
        contentIdentity = encoder.finalize()
    }

    /// True when the commitment asks the presentation pass to reconstruct
    /// (spatially, temporally or both) rather than present each ray as is.
    public var presentsReconstruction: Bool {
        presentationReconstructionRadius > 0 || presentationHistoryWeight > 0
    }
}

public enum RenderColorEncoding: String, Hashable, Sendable {
    case linearSRGB
    case iecSRGB
}

public enum RenderComponentEncoding: String, Hashable, Sendable {
    case normalizedUInt8
    case binary64LittleEndian

    public var bytesPerComponent: Int {
        switch self {
        case .normalizedUInt8: 1
        case .binary64LittleEndian: 8
        }
    }
}

public struct RenderOutputProfile: Hashable, Sendable {
    public let colorEncoding: RenderColorEncoding
    public let componentEncoding: RenderComponentEncoding

    public static let linearPremultipliedRGBA64 = RenderOutputProfile(
        colorEncoding: .linearSRGB,
        componentEncoding: .binary64LittleEndian
    )
    public static let displayPremultipliedRGBA8 = RenderOutputProfile(
        colorEncoding: .iecSRGB,
        componentEncoding: .normalizedUInt8
    )

    public init(
        colorEncoding: RenderColorEncoding,
        componentEncoding: RenderComponentEncoding
    ) {
        self.colorEncoding = colorEncoding
        self.componentEncoding = componentEncoding
    }

    public var bytesPerPixel: Int { componentEncoding.bytesPerComponent * 4 }
}

public enum RenderOutputIntent: String, Hashable, Sendable {
    case presentationOnly
    case offscreenReadback
    case presentationAndReadback
}

public struct RenderRequest: Hashable, Sendable {
    public let scene: RenderScene
    public let viewport: RenderViewport
    public let quality: RenderQualityCommitment
    public let outputProfile: RenderOutputProfile
    public let outputIntent: RenderOutputIntent
    public let samplesPerRay: UInt64
    public let maximumAdmittedSamples: UInt64
    public let contentIdentity: VoxeliaDigest

    public init(
        scene: RenderScene,
        viewport: RenderViewport,
        quality: RenderQualityCommitment,
        outputProfile: RenderOutputProfile,
        outputIntent: RenderOutputIntent
    ) throws {
        let pixels = UInt64(viewport.pixelCount)
        guard pixels <= quality.maximumPixelCount else {
            throw RenderingContractError.pixelBudgetExceeded(
                required: pixels, maximum: quality.maximumPixelCount
            )
        }
        let quotient = scene.camera.depth / quality.sampleStepLength
        guard quotient.isFinite, quotient < Double(UInt64.max) else {
            throw RenderingContractError.samplesPerRayExceeded(
                required: UInt64.max, maximum: quality.maximumSamplesPerRay
            )
        }
        let samples = max(UInt64(1), UInt64(quotient.rounded(.up)))
        guard samples <= quality.maximumSamplesPerRay else {
            throw RenderingContractError.samplesPerRayExceeded(
                required: samples, maximum: quality.maximumSamplesPerRay
            )
        }
        let (total, overflow) = pixels.multipliedReportingOverflow(by: samples)
        guard !overflow else {
            throw RenderingContractError.totalSampleBudgetExceeded(
                required: UInt64.max, maximum: quality.maximumTotalSamples
            )
        }
        guard total <= quality.maximumTotalSamples else {
            throw RenderingContractError.totalSampleBudgetExceeded(
                required: total, maximum: quality.maximumTotalSamples
            )
        }
        // A presentation reconstruction is applied only while the ray raster
        // is mapped onto a drawable; an output that is read back would carry
        // rays the reconstruction never touched, so such a pairing is refused.
        guard !quality.presentsReconstruction
            || outputIntent == .presentationOnly else {
            throw RenderingContractError.presentationReconstructionRequiresPresentationOnly
        }
        self.scene = scene
        self.viewport = viewport
        self.quality = quality
        self.outputProfile = outputProfile
        self.outputIntent = outputIntent
        samplesPerRay = samples
        maximumAdmittedSamples = total
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.request.v1")
        )
        encoder.append(scene.contentIdentity)
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(quality.contentIdentity)
        encoder.append(outputProfile.colorEncoding.rawValue)
        encoder.append(outputProfile.componentEncoding.rawValue)
        encoder.append(outputIntent.rawValue)
        contentIdentity = encoder.finalize()
    }
}

public struct RenderReadback: Hashable, Sendable {
    public let viewport: RenderViewport
    public let profile: RenderOutputProfile
    public let storage: ImmutableByteStorage
    public let contentIdentity: VoxeliaDigest

    public init(
        viewport: RenderViewport,
        profile: RenderOutputProfile,
        storage: ImmutableByteStorage
    ) throws {
        let expected: Int
        do {
            expected = try VoxeliaCheckedArithmetic.product(
                [viewport.pixelCount, profile.bytesPerPixel],
                field: "renderReadbackByteCount"
            )
        } catch {
            throw RenderingContractError.viewportPixelCountOverflow
        }
        guard storage.count == expected else {
            throw RenderingContractError.readbackByteCountMismatch(
                expected: expected, actual: storage.count
            )
        }
        self.viewport = viewport
        self.profile = profile
        self.storage = storage
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.readback.v1")
        )
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(profile.colorEncoding.rawValue)
        encoder.append(profile.componentEncoding.rawValue)
        encoder.append(storage.contentDigest)
        contentIdentity = encoder.finalize()
    }
}

public enum RenderOutput: Hashable, Sendable {
    case presentationCompleted
    case offscreenReadback(RenderReadback)
    case presentationAndReadback(RenderReadback)
}

public struct RenderResult: Hashable, Sendable {
    public let requestIdentity: VoxeliaDigest
    public let sceneIdentity: VoxeliaDigest
    public let viewport: RenderViewport
    public let outputProfile: RenderOutputProfile
    public let output: RenderOutput
    public let accountedSamples: UInt64
    public let contentIdentity: VoxeliaDigest

    public init(
        request: RenderRequest,
        output: RenderOutput,
        accountedSamples: UInt64
    ) throws {
        guard accountedSamples <= request.maximumAdmittedSamples else {
            throw RenderingContractError.accountedSamplesExceeded(
                required: accountedSamples,
                maximum: request.maximumAdmittedSamples
            )
        }
        let readback: RenderReadback?
        switch (request.outputIntent, output) {
        case (.presentationOnly, .presentationCompleted):
            readback = nil
        case (.offscreenReadback, .offscreenReadback(let value)):
            readback = value
        case (.presentationAndReadback, .presentationAndReadback(let value)):
            readback = value
        default:
            throw RenderingContractError.outputIntentMismatch
        }
        if let readback {
            guard readback.viewport == request.viewport else {
                throw RenderingContractError.readbackViewportMismatch
            }
            guard readback.profile == request.outputProfile else {
                throw RenderingContractError.readbackProfileMismatch
            }
        }
        requestIdentity = request.contentIdentity
        sceneIdentity = request.scene.contentIdentity
        viewport = request.viewport
        outputProfile = request.outputProfile
        self.output = output
        self.accountedSamples = accountedSamples
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.result.v1")
        )
        encoder.append(request.contentIdentity)
        encoder.append(accountedSamples)
        switch output {
        case .presentationCompleted:
            encoder.append(UInt8(0))
        case .offscreenReadback(let value):
            encoder.append(UInt8(1))
            encoder.append(value.contentIdentity)
        case .presentationAndReadback(let value):
            encoder.append(UInt8(2))
            encoder.append(value.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}
