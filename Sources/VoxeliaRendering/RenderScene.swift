// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging

public struct RenderScene: Hashable, Sendable {
    public let volume: NativeScalarVolume
    public let camera: ParallelRenderCamera
    public let transferFunction: RenderTransferFunction
    public let background: RenderLinearRGBA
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
}
