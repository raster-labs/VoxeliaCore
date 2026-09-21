// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif
import VoxeliaCore
import VoxeliaImaging

/// Scalar overlays sample explicit offsets independently of the base projection.
/// Caller order is back-to-front tint order, not an overlap winner or a numerical
/// combination of field values. Unknown/excluded/outside layers contribute no tint.
public struct RenderScalarPlaneOverlays: Hashable, Sendable {
    public struct Layer: Hashable, Sendable {
        public let overlay: RenderScalarOverlay
        public let depthOffset: Double
        public init(overlay: RenderScalarOverlay, depthOffset: Double) throws {
            guard depthOffset.isFinite else { throw ImagingContractError.invalidSamplingGrid }
            self.overlay = overlay; self.depthOffset = depthOffset == 0 ? 0 : depthOffset
        }
    }
    public let layers: [Layer]
    public let retainedPayloadBytes: Int
    public let samplerPayloadBytes: Int
    public let contentIdentity: VoxeliaDigest

    public init(layers: [Layer], maximumLayers: Int, maximumRetainedBytes: Int) throws {
        try Task.checkCancellation()
        guard maximumLayers > 0, maximumRetainedBytes >= 0, !layers.isEmpty else {
            throw ScalarPlaneContractError.invalidBudget
        }
        guard layers.count <= maximumLayers else { throw ScalarPlaneContractError.sampleBudgetExceeded }
        var retained = 0
        for layer in layers {
            try Task.checkCancellation()
            let sum = retained.addingReportingOverflow(layer.overlay.retainedPayloadBytes)
            guard !sum.overflow, sum.partialValue <= maximumRetainedBytes else {
                throw ScalarPlaneContractError.workingByteBudgetExceeded
            }
            retained = sum.partialValue
        }
        let samplerBytes = layers.count.multipliedReportingOverflow(by: MemoryLayout<RenderScalarOverlaySampler>.stride)
        guard !samplerBytes.overflow else { throw ScalarPlaneContractError.workOverflow }
        self.layers = layers; retainedPayloadBytes = retained; samplerPayloadBytes = samplerBytes.partialValue
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.rendering.scalar-plane-overlays.v1"))
        encoder.append(UInt64(layers.count))
        for layer in layers {
            try Task.checkCancellation()
            encoder.append(layer.overlay.contentIdentity); try encoder.append(layer.depthOffset)
        }
        contentIdentity = encoder.finalize()
    }

    public func maximumSampleCount(pixelCount: Int) throws -> Int {
        guard pixelCount >= 0 else { throw ScalarPlaneContractError.invalidBudget }
        // One assessment and one scalar read per layer/pixel; never infer cheaper
        // work from empty coverage or transparent style before execution.
        let pairs = layers.count.multipliedReportingOverflow(by: 2)
        let work = pixelCount.multipliedReportingOverflow(by: pairs.partialValue)
        guard !pairs.overflow, !work.overflow else { throw ScalarPlaneContractError.workOverflow }
        return work.partialValue
    }

    func validate(geometry: ScalarSamplingGeometry) throws {
        let rows: [Int]
        switch geometry {
        case .plane: rows = [0, geometry.rows - 1]
        case .rows:
            // Row geometry is already payload-bounded by its owner. Walk it
            // directly below without allocating an additional row-index array.
            for row in 0..<geometry.rows { try validate(row: row, geometry: geometry) }
            return
        }
        for row in rows { try validate(row: row, geometry: geometry) }
    }

    private func validate(row: Int, geometry: ScalarSamplingGeometry) throws {
        for layer in layers {
            try Task.checkCancellation()
            for column in [0, geometry.columns - 1] {
                _ = try geometry.point(column: column, row: row, depthOffset: layer.depthOffset)
            }
        }
    }
}
