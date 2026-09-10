// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

/// Immutable packed fields on one complete world-space geometry. Data identity
/// excludes camera, visibility and appearance, allowing one upload to serve edits
/// and related views. Domain applicability is established by the composition host.
public struct RenderVolumeMaskData: Hashable, Sendable {
    public let masks: [BinaryVoxelMask]
    public let geometry: VoxelCenterGeometry
    public let packedByteCount: Int
    public let contentIdentity: VoxeliaDigest

    public init(masks: [BinaryVoxelMask], maximumMaskCount: Int, maximumPackedBytes: Int) throws {
        try Task.checkCancellation()
        guard maximumMaskCount > 0, maximumPackedBytes >= 0, let first = masks.first else {
            throw RenderingContractError.invalidVolumeMasking
        }
        guard masks.count <= maximumMaskCount else { throw RenderingContractError.volumeMaskBudgetExceeded }
        guard masks.allSatisfy({ $0.geometry == first.geometry }) else { throw ImagingContractError.maskGeometryMismatch }
        let bytes = first.storage.count.multipliedReportingOverflow(by: masks.count)
        guard !bytes.overflow, bytes.partialValue <= maximumPackedBytes else {
            throw RenderingContractError.volumeMaskBudgetExceeded
        }
        self.masks = masks
        geometry = first.geometry
        packedByteCount = bytes.partialValue
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.rendering.volume-mask-data.v1"))
        encoder.append(UInt64(masks.count))
        for mask in masks {
            try Task.checkCancellation()
            encoder.append(mask.fieldIdentity)
        }
        contentIdentity = encoder.finalize()
    }
}

public struct RenderMaskAppearance: Hashable, Sendable {
    public let maskIndex: Int
    public let value: RenderLinearRGBA

    public init(maskIndex: Int, value: RenderLinearRGBA) {
        self.maskIndex = maskIndex
        self.value = value
    }
}

/// Non-destructive sample selection and ordered appearance overrides. A selected
/// visibility bit admits a sample; false rejects it. Outside visibility geometry
/// follows the explicit caller policy. Appearance uses the last matching entry,
/// so overlap priority is the supplied order, never an inferred segment meaning.
/// Overrides replace straight RGBA classification before coverage, illumination
/// and step-length opacity correction. Excluded scalar samples remain excluded.
public struct RenderVolumeMasking: Hashable, Sendable {
    public let data: RenderVolumeMaskData
    public let visibilityMaskIndex: Int?
    public let visibleOutsideMask: Bool
    /// Complements visibility membership after depth reduction for plane/slab
    /// requests. Appearance membership and outside-geometry admission are unchanged.
    public let invertsVisibility: Bool
    public let appearances: [RenderMaskAppearance]
    public let contentIdentity: VoxeliaDigest

    public init(data: RenderVolumeMaskData, visibilityMaskIndex: Int?, visibleOutsideMask: Bool,
                invertsVisibility: Bool = false,
                appearances: [RenderMaskAppearance], maximumAppearanceCount: Int) throws {
        guard maximumAppearanceCount >= 0, !invertsVisibility || visibilityMaskIndex != nil else {
            throw RenderingContractError.invalidVolumeMasking
        }
        guard appearances.count <= maximumAppearanceCount else { throw RenderingContractError.volumeMaskBudgetExceeded }
        if let index = visibilityMaskIndex, !data.masks.indices.contains(index) {
            throw RenderingContractError.invalidVolumeMasking
        }
        guard appearances.allSatisfy({ data.masks.indices.contains($0.maskIndex) }) else {
            throw RenderingContractError.invalidVolumeMasking
        }
        self.data = data
        self.visibilityMaskIndex = visibilityMaskIndex
        self.visibleOutsideMask = visibleOutsideMask
        self.invertsVisibility = invertsVisibility
        self.appearances = appearances
        // Default requests retain the original canonical encoding exactly.
        let domain = invertsVisibility ? "voxelia.rendering.volume-masking.inverted.v1" : "voxelia.rendering.volume-masking.v1"
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain(domain))
        encoder.append(data.contentIdentity)
        encoder.append(visibilityMaskIndex != nil)
        if let index = visibilityMaskIndex { encoder.append(UInt64(index)) }
        encoder.append(visibleOutsideMask)
        encoder.append(UInt64(appearances.count))
        for appearance in appearances {
            try Task.checkCancellation()
            encoder.append(UInt64(appearance.maskIndex))
            try encoder.append(appearance.value.red)
            try encoder.append(appearance.value.green)
            try encoder.append(appearance.value.blue)
            try encoder.append(appearance.value.opacity)
        }
        contentIdentity = encoder.finalize()
        try Task.checkCancellation()
    }
}

/// Prepared CPU evaluation delegates categorical geometry and bit access to the
/// existing imaging sampler. It never resamples the scalar field or its gradient.
public struct RenderVolumeMaskingSampler: Sendable {
    private let masking: RenderVolumeMasking
    private let samplers: [BinaryVoxelMaskSampler]

    public init(masking: RenderVolumeMasking) throws {
        self.masking = masking
        samplers = try masking.data.masks.map { try BinaryVoxelMaskSampler(mask: $0) }
    }

    public func allows(_ point: FinitePoint3D) throws -> Bool {
        guard let index = masking.visibilityMaskIndex else { return true }
        guard let included = try samplers[index].contains(atWorldPoint: point) else {
            return masking.visibleOutsideMask
        }
        return masking.invertsVisibility ? !included : included
    }

    public func appearance(at point: FinitePoint3D) throws -> RenderLinearRGBA? {
        for appearance in masking.appearances.reversed() {
            if try samplers[appearance.maskIndex].contains(atWorldPoint: point) == true { return appearance.value }
        }
        return nil
    }
}
