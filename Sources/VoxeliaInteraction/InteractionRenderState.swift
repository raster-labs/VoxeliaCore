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
    public let clipping: RenderVolumeClipping?
    public let masking: RenderVolumeMasking?
    public let contentIdentity: VoxeliaDigest

    public init(
        camera: ParallelRenderCamera,
        viewport: RenderViewport,
        transferFunction: RenderTransferFunction,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws {
        self.camera = camera
        self.viewport = viewport
        self.transferFunction = transferFunction
        self.region = region
        self.clipping = clipping
        self.masking = masking

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(clipping == nil ? (region == nil
                ? "voxelia.interaction.render-state.v1" : "voxelia.interaction.render-state.v2")
                : "voxelia.interaction.render-state.v3")
        )
        encoder.append(camera.contentIdentity)
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(transferFunction.contentIdentity)
        if let region { encoder.append(region.contentIdentity) }
        if let clipping { encoder.append(clipping.contentIdentity) }
        if let masking {
            encoder.append("volume-masking.v1")
            encoder.append(masking.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}
