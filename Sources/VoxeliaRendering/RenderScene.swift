// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging

/// Renderer-neutral volume illumination selected as part of scene identity.
public enum RenderVolumeLighting: UInt8, Hashable, Sendable {
    case none = 0
    /// A camera-aligned light using gradients measured in physical space.
    case physicalGradientHeadlight = 1
}

public struct RenderScene: Hashable, Sendable {
    public let volume: NativeScalarVolume
    public let camera: ParallelRenderCamera
    public let transferFunction: RenderTransferFunction
    public let background: RenderLinearRGBA
    public let lighting: RenderVolumeLighting
    public let contentIdentity: VoxeliaDigest

    public init(
        volume: NativeScalarVolume,
        camera: ParallelRenderCamera,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA
    ) throws {
        self.volume = volume
        self.camera = camera
        self.transferFunction = transferFunction
        self.background = background
        lighting = .none
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scene.v1")
        )
        encoder.append(volume.contentIdentity)
        encoder.append(camera.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        contentIdentity = encoder.finalize()
    }

    public init(
        volume: NativeScalarVolume,
        camera: ParallelRenderCamera,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA,
        lighting: RenderVolumeLighting
    ) throws {
        self.volume = volume
        self.camera = camera
        self.transferFunction = transferFunction
        self.background = background
        self.lighting = lighting
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scene.v2")
        )
        encoder.append(volume.contentIdentity)
        encoder.append(camera.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        encoder.append(lighting.rawValue)
        contentIdentity = encoder.finalize()
    }
}
