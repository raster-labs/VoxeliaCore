// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif
import VoxeliaCore

/// Explicit back-to-front tint order across categorical appearances and scalar
/// layers. Each input occurs exactly once: an order cannot silently omit a layer
/// or amplify it through repetition. Indices refer to the associated request's
/// appearance/layer arrays, not mask storage indices or domain identifiers.
/// This value alone does not opt a rendering request into mixed composition.
public struct RenderPlaneOverlayOrder: Hashable, Sendable {
    public enum Entry: Hashable, Sendable {
        case maskAppearance(Int)
        case scalarLayer(Int)
    }

    public let entries: [Entry]
    public let maskAppearanceCount: Int
    public let scalarLayerCount: Int
    public let contentIdentity: VoxeliaDigest

    public init(entries: [Entry], maskAppearanceCount: Int, scalarLayerCount: Int,
                maximumLayers: Int) throws {
        try Task.checkCancellation()
        guard maskAppearanceCount >= 0, scalarLayerCount >= 0, maximumLayers > 0 else {
            throw ScalarPlaneContractError.invalidBudget
        }
        let count = maskAppearanceCount.addingReportingOverflow(scalarLayerCount)
        guard !count.overflow else { throw ScalarPlaneContractError.workOverflow }
        guard count.partialValue <= maximumLayers else { throw ScalarPlaneContractError.sampleBudgetExceeded }
        guard !entries.isEmpty, entries.count == count.partialValue else {
            throw RenderingContractError.invalidVolumeMasking
        }
        // Bound scratch before allocating it. Unique, in-range entries with the
        // exact total count prove complete coverage of both index domains.
        var seen = Set<Entry>()
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.rendering.plane-overlay-order.v1"))
        encoder.append(UInt64(maskAppearanceCount)); encoder.append(UInt64(scalarLayerCount))
        for entry in entries {
            try Task.checkCancellation()
            let index: Int
            let limit: Int
            let kind: UInt8
            switch entry {
            case .maskAppearance(let value): index = value; limit = maskAppearanceCount; kind = 0
            case .scalarLayer(let value): index = value; limit = scalarLayerCount; kind = 1
            }
            guard index >= 0, index < limit, seen.insert(entry).inserted else {
                throw RenderingContractError.invalidVolumeMasking
            }
            encoder.append(kind); encoder.append(UInt64(index))
        }
        self.entries = entries
        self.maskAppearanceCount = maskAppearanceCount
        self.scalarLayerCount = scalarLayerCount
        contentIdentity = encoder.finalize()
    }
}
