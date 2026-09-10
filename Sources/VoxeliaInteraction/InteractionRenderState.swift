// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering

public struct InteractionRenderState: Hashable, Sendable {
    public let camera: ParallelRenderCamera
    public let viewport: RenderViewport
    public let transferFunction: RenderTransferFunction
    public let region: VoxelRegion3D?
    public let contentIdentity: VoxeliaDigest

    public init(
        camera: ParallelRenderCamera,
        viewport: RenderViewport,
        transferFunction: RenderTransferFunction,
        region: VoxelRegion3D? = nil
    ) throws {
        self.camera = camera
        self.viewport = viewport
        self.transferFunction = transferFunction
        self.region = region

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(region == nil
                ? "voxelia.interaction.render-state.v1" : "voxelia.interaction.render-state.v2")
        )
        encoder.append(camera.contentIdentity)
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(transferFunction.contentIdentity)
        if let region { encoder.append(region.contentIdentity) }
        contentIdentity = encoder.finalize()
    }
}
