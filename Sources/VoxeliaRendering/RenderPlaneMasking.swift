// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging

/// Categorical depth reduction is explicit and independent of scalar MIP/MinIP
/// or mean reduction. A single offset requests a plane; multiple offsets form
/// a union or intersection of membership. No interpolation of bits occurs.
public enum RenderMaskDepthReduction: UInt8, Hashable, Sendable {
    case any = 0
    case all = 1
}

/// Reuses the volume's immutable packed data and explicit mask selection.
/// Appearance blends straight linear RGB over included scalar classification;
/// its opacity controls tint strength, without changing scalar coverage.
/// Visibility may remove scalar output but cannot revive excluded samples.
/// The last matching appearance wins before this one linear-light blend.
public struct RenderPlaneMasking: Hashable, Sendable {
    public let selection: RenderVolumeMasking
    public let depth: ScalarSamplingDepth
    public let reduction: RenderMaskDepthReduction
    public let contentIdentity: VoxeliaDigest

    public init(selection: RenderVolumeMasking, depth: ScalarSamplingDepth,
                reduction: RenderMaskDepthReduction) throws {
        self.selection = selection
        self.depth = depth
        self.reduction = reduction
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.rendering.plane-masking.v1"))
        encoder.append(selection.contentIdentity)
        encoder.append(depth.contentIdentity)
        encoder.append(reduction.rawValue)
        contentIdentity = encoder.finalize()
    }

    public func maximumSampleCount(pixelCount: Int) throws -> Int {
        guard pixelCount >= 0 else { throw ScalarPlaneContractError.invalidBudget }
        let tests = selection.appearances.count.addingReportingOverflow(selection.visibilityMaskIndex == nil ? 0 : 1)
        let samples = tests.partialValue.multipliedReportingOverflow(by: depth.sampleCount)
        let total = samples.partialValue.multipliedReportingOverflow(by: pixelCount)
        guard !tests.overflow, !samples.overflow, !total.overflow else { throw ScalarPlaneContractError.workOverflow }
        return total.partialValue
    }

    /// Prepared sampler array payload; source bytes remain shared and immutable.
    public var samplerPayloadBytes: Int {
        get throws {
            let bytes = selection.data.masks.count.multipliedReportingOverflow(by: MemoryLayout<BinaryVoxelMaskSampler>.stride)
            guard !bytes.overflow else { throw ScalarPlaneContractError.workOverflow }
            return bytes.partialValue
        }
    }

    func validate(geometry: ScalarSamplingGeometry) throws {
        switch geometry {
        case .plane(let grid): try validate(grid: grid)
        case .rows(let rows):
            for row in 0..<rows.rows {
                if row & 127 == 0 { try Task.checkCancellation() }
                for column in [0, rows.columns - 1] {
                    for offset in [depth.firstOffset, depth.lastOffset] {
                        _ = try rows.point(column: column, row: row, depthOffset: offset)
                    }
                }
            }
        }
    }

    func validate(grid: ScalarSamplingGrid) throws {
        for column in [0, grid.columns - 1] {
            for row in [0, grid.rows - 1] {
                for offset in [depth.firstOffset, depth.lastOffset] {
                    _ = try grid.point(column: column, row: row, depthOffset: offset)
                }
            }
        }
    }
}

/// Numerical reference uses the existing nearest sampler, including its
/// half-open support and increasing-index ties. Depth is never inferred.
public struct RenderPlaneMaskingSampler: Sendable {
    private let masking: RenderPlaneMasking
    private let geometry: ScalarSamplingGeometry
    private let samplers: [BinaryVoxelMaskSampler]

    public init(masking: RenderPlaneMasking, grid: ScalarSamplingGrid) throws {
        try self.init(masking: masking, geometry: .plane(grid))
    }

    public init(masking: RenderPlaneMasking, geometry: ScalarSamplingGeometry) throws {
        try Task.checkCancellation()
        try masking.validate(geometry: geometry)
        self.masking = masking
        self.geometry = geometry
        samplers = try masking.selection.data.masks.map {
            try Task.checkCancellation()
            return try BinaryVoxelMaskSampler(mask: $0)
        }
    }

    public func allows(column: Int, row: Int) throws -> Bool {
        guard let index = masking.selection.visibilityMaskIndex else { return true }
        let inverted = masking.selection.invertsVisibility
        // Outside policy is expressed as final admission, so convert it to
        // membership before reduction and complement the reduced result once.
        let outside = inverted ? !masking.selection.visibleOutsideMask : masking.selection.visibleOutsideMask
        let included = try membership(index: index, column: column, row: row, outside: outside)
        return inverted ? !included : included
    }

    public func appearance(column: Int, row: Int) throws -> RenderLinearRGBA? {
        for appearance in masking.selection.appearances.reversed() {
            if try membership(index: appearance.maskIndex, column: column, row: row, outside: false) {
                return appearance.value
            }
        }
        return nil
    }

    /// Samples one appearance using the existing depth and outside policy.
    public func appearance(at index: Int, column: Int, row: Int) throws -> RenderLinearRGBA? {
        guard masking.selection.appearances.indices.contains(index) else {
            throw RenderingContractError.invalidVolumeMasking
        }
        let appearance = masking.selection.appearances[index]
        return try membership(index: appearance.maskIndex, column: column, row: row, outside: false)
            ? appearance.value : nil
    }

    private func membership(index: Int, column: Int, row: Int, outside: Bool) throws -> Bool {
        for sample in 0..<masking.depth.sampleCount {
            try Task.checkCancellation()
            let point = try geometry.point(column: column, row: row, depthOffset: masking.depth.offset(at: sample))
            let included = try samplers[index].contains(atWorldPoint: point) ?? outside
            if masking.reduction == .any, included { return true }
            if masking.reduction == .all, !included { return false }
        }
        return masking.reduction == .all
    }
}
