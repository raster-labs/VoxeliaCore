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

/// Optional reconstruction of the scalar field used only for illumination.
/// Classification and opacity always sample the original scalar field.
public enum RenderGradientFieldFilter: UInt8, Hashable, Sendable {
    case none = 0
    /// Separable, edge-clamped [1, 6, 15, 20, 15, 6, 1] / 64 convolution.
    /// Excluded centres stay excluded; included neighbours are renormalized.
    case binomialSevenTap = 1
}

/// Consumer-supplied confidence policy for the physical-gradient headlight.
///
/// Core measures gradients in calibrated scalar units per millimetre but has
/// no opinion about which magnitudes are meaningful for a given source; the
/// consumer that understands the scalar domain supplies the ramp. Below the
/// ramp a sample's gradient is treated as acquisition noise with no surface
/// direction and keeps its unshaded material colour; at and above it the
/// full headlight applies. With no field filter, zero preserves the
/// historical hard shading byte-for-byte. The stencil radius widens the central-difference baseline
/// used for the normal; one is the historical stencil.
public struct RenderHeadlightPolicy: Hashable, Sendable {
    public static let minimumGradientStencilRadius = 1
    public static let maximumGradientStencilRadius = 4

    /// Gradient magnitude, in calibrated scalar units per millimetre, at
    /// which shading reaches full strength. Zero disables the ramp.
    public let gradientConfidenceRamp: Double
    /// Central-difference half-width in voxels along each axis.
    public let gradientStencilRadius: Int
    /// Optional alternate half-width selected only by a quality commitment
    /// that explicitly requests preview shading. The primary radius remains
    /// the full-detail definition. Core supplies no domain-specific value.
    public let previewGradientStencilRadius: Int?
    /// Filtering applies identically to primary and preview illumination.
    public let gradientFieldFilter: RenderGradientFieldFilter
    public let contentIdentity: VoxeliaDigest

    public init(
        gradientConfidenceRamp: Double,
        gradientStencilRadius: Int,
        previewGradientStencilRadius: Int? = nil,
        gradientFieldFilter: RenderGradientFieldFilter = .none
    ) throws {
        guard gradientConfidenceRamp.isFinite, gradientConfidenceRamp >= 0,
              gradientStencilRadius >= Self.minimumGradientStencilRadius,
              gradientStencilRadius <= Self.maximumGradientStencilRadius else {
            throw RenderingContractError.invalidHeadlightPolicy
        }
        if let previewGradientStencilRadius,
           !(Self.minimumGradientStencilRadius...Self.maximumGradientStencilRadius)
               .contains(previewGradientStencilRadius) {
            throw RenderingContractError.invalidHeadlightPolicy
        }
        self.gradientConfidenceRamp = gradientConfidenceRamp == 0 ? 0 : gradientConfidenceRamp
        self.gradientStencilRadius = gradientStencilRadius
        self.previewGradientStencilRadius = previewGradientStencilRadius
        self.gradientFieldFilter = gradientFieldFilter
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(gradientFieldFilter != .none
                ? "voxelia.rendering.headlight-policy.v3"
                : (previewGradientStencilRadius == nil
                    ? "voxelia.rendering.headlight-policy.v1"
                    : "voxelia.rendering.headlight-policy.v2"))
        )
        try encoder.append(self.gradientConfidenceRamp)
        encoder.append(UInt64(gradientStencilRadius))
        if let previewGradientStencilRadius {
            encoder.append(UInt64(previewGradientStencilRadius))
        }
        if gradientFieldFilter != .none {
            encoder.append(previewGradientStencilRadius != nil)
            encoder.append(gradientFieldFilter.rawValue)
        }
        contentIdentity = encoder.finalize()
    }
}

public struct RenderScene: Hashable, Sendable {
    public let volume: NativeScalarVolume
    public let camera: ParallelRenderCamera
    /// Optional non-destructive selection in the volume's continuous voxel coordinates.
    public let region: VoxelRegion3D?
    public let clipping: RenderVolumeClipping?
    public let masking: RenderVolumeMasking?
    public let transferFunction: RenderTransferFunction
    public let background: RenderLinearRGBA
    public let lighting: RenderVolumeLighting
    /// Present only when the consumer supplied a headlight policy through the
    /// policy-bearing initializer. Absent means the historical hard shading
    /// over a one-voxel stencil.
    public let headlightPolicy: RenderHeadlightPolicy?
    public let contentIdentity: VoxeliaDigest
    /// Identity of everything a presentation of this scene shows apart from
    /// the camera: the volume, the transfer function, the background, the
    /// lighting and the headlight policy. A retained presentation history is
    /// keyed on it so a raster of other content is never blended in.
    public let presentationContentIdentity: VoxeliaDigest

    public init(
        volume: NativeScalarVolume,
        camera: ParallelRenderCamera,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws {
        try region?.requireDimensions(volume.layout.dimensions)
        self.region = region
        self.clipping = clipping
        self.masking = masking
        self.volume = volume
        self.camera = camera
        self.transferFunction = transferFunction
        self.background = background
        lighting = .none
        headlightPolicy = nil
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(clipping == nil ? (region == nil
                ? "voxelia.rendering.scene.v1" : "voxelia.rendering.scene-region.v1")
                : "voxelia.rendering.scene-clipping.v1")
        )
        encoder.append(volume.contentIdentity)
        encoder.append(camera.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        if let region { encoder.append(region.contentIdentity) }
        if let clipping { encoder.append(clipping.contentIdentity) }
        if let masking {
            encoder.append("volume-masking.v1")
            encoder.append(masking.contentIdentity)
        }
        contentIdentity = encoder.finalize()
        presentationContentIdentity = try Self.presentationIdentity(
            volume: volume,
            transferFunction: transferFunction,
            background: background,
            lighting: lighting,
            headlightPolicy: headlightPolicy,
            region: region,
            clipping: clipping,
            masking: masking
        )
    }

    public init(
        volume: NativeScalarVolume,
        camera: ParallelRenderCamera,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA,
        lighting: RenderVolumeLighting,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws {
        try region?.requireDimensions(volume.layout.dimensions)
        self.region = region
        self.clipping = clipping
        self.masking = masking
        self.volume = volume
        self.camera = camera
        self.transferFunction = transferFunction
        self.background = background
        self.lighting = lighting
        headlightPolicy = nil
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(clipping == nil ? (region == nil
                ? "voxelia.rendering.scene.v2" : "voxelia.rendering.scene-region.v2")
                : "voxelia.rendering.scene-clipping.v2")
        )
        encoder.append(volume.contentIdentity)
        encoder.append(camera.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        encoder.append(lighting.rawValue)
        if let region { encoder.append(region.contentIdentity) }
        if let clipping { encoder.append(clipping.contentIdentity) }
        if let masking {
            encoder.append("volume-masking.v1")
            encoder.append(masking.contentIdentity)
        }
        contentIdentity = encoder.finalize()
        presentationContentIdentity = try Self.presentationIdentity(
            volume: volume,
            transferFunction: transferFunction,
            background: background,
            lighting: lighting,
            headlightPolicy: headlightPolicy,
            region: region,
            clipping: clipping,
            masking: masking
        )
    }

    /// Policy-bearing initializer. The policy is meaningful only for the
    /// physical-gradient headlight; supplying it for an unlit scene refuses.
    public init(
        volume: NativeScalarVolume,
        camera: ParallelRenderCamera,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA,
        lighting: RenderVolumeLighting,
        headlightPolicy: RenderHeadlightPolicy,
        region: VoxelRegion3D? = nil,
        clipping: RenderVolumeClipping? = nil,
        masking: RenderVolumeMasking? = nil
    ) throws {
        guard lighting == .physicalGradientHeadlight else {
            throw RenderingContractError.invalidHeadlightPolicy
        }
        try region?.requireDimensions(volume.layout.dimensions)
        self.region = region
        self.clipping = clipping
        self.masking = masking
        self.volume = volume
        self.camera = camera
        self.transferFunction = transferFunction
        self.background = background
        self.lighting = lighting
        self.headlightPolicy = headlightPolicy
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(clipping == nil ? (region == nil
                ? "voxelia.rendering.scene.v3" : "voxelia.rendering.scene-region.v3")
                : "voxelia.rendering.scene-clipping.v3")
        )
        encoder.append(volume.contentIdentity)
        encoder.append(camera.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        encoder.append(lighting.rawValue)
        encoder.append(headlightPolicy.contentIdentity)
        if let region { encoder.append(region.contentIdentity) }
        if let clipping { encoder.append(clipping.contentIdentity) }
        if let masking {
            encoder.append("volume-masking.v1")
            encoder.append(masking.contentIdentity)
        }
        contentIdentity = encoder.finalize()
        presentationContentIdentity = try Self.presentationIdentity(
            volume: volume,
            transferFunction: transferFunction,
            background: background,
            lighting: lighting,
            headlightPolicy: headlightPolicy,
            region: region,
            clipping: clipping,
            masking: masking
        )
    }

    private static func presentationIdentity(
        volume: NativeScalarVolume,
        transferFunction: RenderTransferFunction,
        background: RenderLinearRGBA,
        lighting: RenderVolumeLighting,
        headlightPolicy: RenderHeadlightPolicy?,
        region: VoxelRegion3D?,
        clipping: RenderVolumeClipping?,
        masking: RenderVolumeMasking?
    ) throws -> VoxeliaDigest {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(headlightPolicy?.gradientFieldFilter != nil
                && headlightPolicy?.gradientFieldFilter != RenderGradientFieldFilter.none
                ? "voxelia.rendering.scene-presentation.v3"
                : (headlightPolicy?.previewGradientStencilRadius == nil
                    ? "voxelia.rendering.scene-presentation.v1"
                    : "voxelia.rendering.scene-presentation.v2"))
        )
        encoder.append(volume.contentIdentity)
        encoder.append(transferFunction.contentIdentity)
        try encoder.append(background.red)
        try encoder.append(background.green)
        try encoder.append(background.blue)
        try encoder.append(background.opacity)
        encoder.append(lighting.rawValue)
        if let headlightPolicy {
            try encoder.append(headlightPolicy.gradientConfidenceRamp)
            encoder.append(UInt64(headlightPolicy.gradientStencilRadius))
            if let preview = headlightPolicy.previewGradientStencilRadius {
                encoder.append(UInt64(preview))
            }
            if headlightPolicy.gradientFieldFilter != .none {
                encoder.append(headlightPolicy.previewGradientStencilRadius != nil)
                encoder.append(headlightPolicy.gradientFieldFilter.rawValue)
            }
        }
        if let region {
            encoder.append("voxel-region.v1")
            encoder.append(region.contentIdentity)
        }
        if let clipping {
            encoder.append("volume-clipping.v1")
            encoder.append(clipping.contentIdentity)
        }
        if let masking {
            encoder.append("volume-masking.v1")
            encoder.append(masking.contentIdentity)
        }
        return encoder.finalize()
    }

}
