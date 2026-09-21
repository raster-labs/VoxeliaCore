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

/// Immutable scalar appearance input, not binary membership. The caller supplies
/// an explicit normalized mapping of stored integer values to tint strength.
/// Calibration is not applied. Domain meaning and applicability belong upstream.
/// This contract alone does not attach an overlay to any rendering request.
public struct RenderScalarOverlay: Hashable, Sendable {
    public let volume: NativeScalarVolume
    public let component: Int
    /// Explicit nil asserts all source voxels are assessed; it never means
    /// unknown coverage. Source support and stored-value exclusions still apply.
    public let assessment: BinaryVoxelMask?
    public let mapping: WindowMapping
    public let color: RenderLinearRGBA
    public let retainedPayloadBytes: Int
    public let contentIdentity: VoxeliaDigest

    public init(volume: NativeScalarVolume, component: Int, assessment: BinaryVoxelMask?,
                mapping: WindowMapping, color: RenderLinearRGBA, maximumRetainedBytes: Int) throws {
        try Task.checkCancellation()
        guard maximumRetainedBytes >= 0 else { throw RenderingContractError.invalidVolumeMasking }
        if let assessment {
            guard volume.geometry == assessment.geometry else { throw ImagingContractError.maskGeometryMismatch }
        }
        guard mapping.outputRange == .normalized else { throw ScalarPresentationContractError.invalidOutputRange }
        let bytes = volume.storage.count.addingReportingOverflow(assessment?.storage.count ?? 0)
        guard !bytes.overflow, bytes.partialValue <= maximumRetainedBytes else {
            throw RenderingContractError.volumeMaskBudgetExceeded
        }
        _ = try ScalarVolumeSampler(volume: volume, component: component)
        self.volume = volume; self.component = component; self.assessment = assessment
        self.mapping = mapping; self.color = color; retainedPayloadBytes = bytes.partialValue
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.rendering.scalar-overlay.v1"))
        encoder.append(volume.contentIdentity)
        encoder.append(volume.sourceIdentity.digest)
        encoder.append(UInt64(component))
        if let assessment { encoder.append(assessment.fieldIdentity) } else { encoder.append(UInt8(0)) }
        encoder.append(mapping.contentIdentity)
        try encoder.append(color.red); try encoder.append(color.green)
        try encoder.append(color.blue); try encoder.append(color.opacity)
        contentIdentity = encoder.finalize()
        try Task.checkCancellation()
    }
}

/// Exact stored integer evidence remains separate from its binary64 display
/// mapping. An assessed zero-strength tint is not unassessed or outside support.
public struct RenderScalarOverlayValue: Hashable, Sendable {
    public let storedValue: Int64
    public let appearance: RenderLinearRGBA
}

public enum RenderScalarOverlaySample: Hashable, Sendable {
    case outsideSource
    case unassessed
    case excluded
    case assessed(RenderScalarOverlayValue)
}

/// One exact nearest geometry query drives both value and assessment reads.
/// Closed outer support and increasing-index ties follow ScalarVolumeSampler;
/// no second rounded mask coordinate can disagree at a boundary. No image,
/// normalized volume, mask conversion or resource allocation is produced.
public struct RenderScalarOverlaySampler: Sendable {
    private let overlay: RenderScalarOverlay
    private let sampler: ScalarVolumeSampler

    public init(overlay: RenderScalarOverlay) throws {
        try Task.checkCancellation()
        self.overlay = overlay
        sampler = try .init(volume: overlay.volume, component: overlay.component)
    }

    public func sample(atWorldPoint point: FinitePoint3D) throws -> RenderScalarOverlaySample {
        try Task.checkCancellation()
        let indices = sampler.nearestVoxelIndices(atWorldPoint: point)
        guard let x = indices.x, let y = indices.y, let z = indices.z else { return .outsideSource }
        if let assessment = overlay.assessment {
            guard try assessment.contains(x: x, y: y, z: z) else { return .unassessed }
        }
        let value = try overlay.volume.storedInteger(x: x, y: y, z: z, component: overlay.component)
        guard !overlay.volume.storedValueExclusion.excludes(value) else { return .excluded }
        let strength = try overlay.mapping.apply(to: Double(value))
        let appearance = try RenderLinearRGBA(red: overlay.color.red, green: overlay.color.green,
            blue: overlay.color.blue, opacity: overlay.color.opacity * strength)
        try Task.checkCancellation()
        return .assessed(.init(storedValue: value, appearance: appearance))
    }
}
