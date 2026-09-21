// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaStorage

/// Exact index-plane replacement within one immutable mask geometry. No interpolation.
public struct BinaryMaskPlaneCopy: Hashable, Sendable {
    public let axis: VolumeAxis
    public let sourceIndex: Int
    public let destinationIndices: [Int]

    public init(axis: VolumeAxis, sourceIndex: Int, destinationIndices: [Int]) {
        self.axis = axis
        self.sourceIndex = sourceIndex
        self.destinationIndices = destinationIndices
    }
}

public enum BinaryMaskPlaneCopyError: Error, Equatable, Sendable {
    case invalidAxis, invalidLimits, planeOutsideGeometry, planeLimitExceeded, assignmentLimitExceeded
}

public enum BinaryMaskPlaneCopyRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidAxis"), row("002", "invalidLimits"), row("003", "planeOutsideGeometry"),
        row("004", "planeLimitExceeded"), row("005", "assignmentLimitExceeded")
    ]

    public static func identity(for error: BinaryMaskPlaneCopyError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidAxis: all[0]
        case .invalidLimits: all[1]
        case .planeOutsideGeometry: all[2]
        case .planeLimitExceeded: all[3]
        case .assignmentLimitExceeded: all[4]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-MCOPY-\(suffix)", severity: .safety,
              typeName: "BinaryMaskPlaneCopyError", caseName: name)
    }
}

extension BinaryVoxelMask {
    /// Replaces each destination plane, including clearing bits absent in the original source plane.
    /// Reads always come from the immutable input, even if destinations include the source plane.
    /// Repeated destinations are explicit ordered operations and count against both limits.
    /// An empty destination list preserves identity and requires no output allocation.
    public func copyingPlane(_ copy: BinaryMaskPlaneCopy, maximumPlanes: Int,
                             maximumVoxelAssignments: Int, budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        try Task.checkCancellation()
        guard maximumPlanes >= 0, maximumVoxelAssignments >= 0 else {
            throw BinaryMaskPlaneCopyError.invalidLimits
        }
        guard copy.destinationIndices.count <= maximumPlanes else {
            throw BinaryMaskPlaneCopyError.planeLimitExceeded
        }
        let size = geometry.dimensions
        let shape: (depth: Int, width: Int, height: Int)
        switch copy.axis {
        case .x: shape = (size.x, size.y, size.z)
        case .y: shape = (size.y, size.x, size.z)
        case .z: shape = (size.z, size.x, size.y)
        case .component: throw BinaryMaskPlaneCopyError.invalidAxis
        }
        guard (0..<shape.depth).contains(copy.sourceIndex) else {
            throw BinaryMaskPlaneCopyError.planeOutsideGeometry
        }
        let plane = shape.width.multipliedReportingOverflow(by: shape.height)
        let assignments = plane.partialValue.multipliedReportingOverflow(by: copy.destinationIndices.count)
        guard !plane.overflow, !assignments.overflow, assignments.partialValue <= maximumVoxelAssignments else {
            throw BinaryMaskPlaneCopyError.assignmentLimitExceeded
        }
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-plane-copy.v1"))
        encoder.append(fieldIdentity)
        encoder.append(copy.axis.rawValue)
        encoder.append(UInt64(copy.sourceIndex))
        encoder.append(UInt64(copy.destinationIndices.count))
        for (offset, index) in copy.destinationIndices.enumerated() {
            if offset.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard (0..<shape.depth).contains(index) else { throw BinaryMaskPlaneCopyError.planeOutsideGeometry }
            encoder.append(UInt64(index))
        }
        guard !copy.destinationIndices.isEmpty else { return self }
        guard storage.count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: storage.count, maximum: budget.maximumBytes)
        }
        try Task.checkCancellation()
        var bytes = [UInt8](repeating: 0, count: storage.count)
        for index in bytes.indices {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            bytes[index] = try storage.byte(at: index)
        }
        for destination in copy.destinationIndices {
            for ordinal in 0..<plane.partialValue {
                if ordinal.isMultiple(of: 4096) { try Task.checkCancellation() }
                let u = ordinal % shape.width, v = ordinal / shape.width
                let source = try planeCopyFlatIndex(axis: copy.axis, plane: copy.sourceIndex, u: u, v: v)
                let target = try planeCopyFlatIndex(axis: copy.axis, plane: destination, u: u, v: v)
                let included = try storage.byte(at: source / 8) & (UInt8(1) << (source % 8)) != 0
                let bit = UInt8(1) << (target % 8)
                if included { bytes[target / 8] |= bit } else { bytes[target / 8] &= ~bit }
            }
        }
        try Task.checkCancellation()
        return try BinaryVoxelMask(packedBits: .init(adopting: bytes, budget: budget), geometry: geometry,
            sourceIdentity: .init(domain: VoxeliaDigestDomain("voxelia.imaging.derived-mask.v1"),
                                  canonicalPayload: encoder.finalize().bytes))
    }

    private func planeCopyFlatIndex(axis: VolumeAxis, plane: Int, u: Int, v: Int) throws -> Int {
        let size = geometry.dimensions
        switch axis {
        case .x: return (v * size.y + u) * size.x + plane
        case .y: return (v * size.y + plane) * size.x + u
        case .z: return (plane * size.y + v) * size.x + u
        case .component: throw BinaryMaskPlaneCopyError.invalidAxis
        }
    }
}
