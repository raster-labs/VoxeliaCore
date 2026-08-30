// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaRendering

public struct InteractionRenderState: Hashable, Sendable {
    public let camera: ParallelRenderCamera
    public let viewport: RenderViewport
    public let transferFunction: RenderTransferFunction
    public let contentIdentity: VoxeliaDigest

    public init(
        camera: ParallelRenderCamera,
        viewport: RenderViewport,
        transferFunction: RenderTransferFunction
    ) throws {
        self.camera = camera
        self.viewport = viewport
        self.transferFunction = transferFunction

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.render-state.v1")
        )
        encoder.append(camera.contentIdentity)
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(transferFunction.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}
