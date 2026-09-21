// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import VoxeliaCore
import VoxeliaStorage

/// Explicit same-grid index planes; no resampling, registration or interpretation.
public struct ScalarBytePlaneCopy: Hashable, Sendable {
    public let axis: VolumeAxis
    public let sourceIndex: Int
    public let destinationIndices: [Int]

    public init(axis: VolumeAxis, sourceIndex: Int, destinationIndices: [Int]) {
        self.axis = axis
        self.sourceIndex = sourceIndex
        self.destinationIndices = destinationIndices
    }
}

public enum ScalarBytePlaneCopyError: Error, Equatable, Sendable {
    case invalidAxis, invalidLimits, planeOutsideGeometry, planeLimitExceeded, assignmentLimitExceeded
}

public enum ScalarBytePlaneCopyRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidAxis"), row("002", "invalidLimits"), row("003", "planeOutsideGeometry"),
        row("004", "planeLimitExceeded"), row("005", "assignmentLimitExceeded")
    ]

    public static func identity(for error: ScalarBytePlaneCopyError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidAxis: all[0]
        case .invalidLimits: all[1]
        case .planeOutsideGeometry: all[2]
        case .planeLimitExceeded: all[3]
        case .assignmentLimitExceeded: all[4]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-BCOPY-\(suffix)", severity: .safety,
              typeName: "ScalarBytePlaneCopyError", caseName: name)
    }
}

extension NativeScalarVolume {
    /// Replaces complete destination planes with exact original stored values,
    /// including zero. Reads never observe earlier writes. Duplicate destinations
    /// count against both ceilings. No expanded per-voxel edit list is allocated.
    public func copyingPlane(_ copy: ScalarBytePlaneCopy, maximumPlanes: Int,
                             maximumVoxelAssignments: Int, budget: ByteStorageBudget) throws -> NativeScalarVolume {
        try Task.checkCancellation()
        try requireEditableBytes()
        guard maximumPlanes >= 0, maximumVoxelAssignments >= 0 else { throw ScalarBytePlaneCopyError.invalidLimits }
        guard copy.destinationIndices.count <= maximumPlanes else { throw ScalarBytePlaneCopyError.planeLimitExceeded }
        let size = geometry.dimensions
        let depth: Int
        let width: Int
        let height: Int
        switch copy.axis {
        case .x: (depth, width, height) = (size.x, size.y, size.z)
        case .y: (depth, width, height) = (size.y, size.x, size.z)
        case .z: (depth, width, height) = (size.z, size.x, size.y)
        case .component: throw ScalarBytePlaneCopyError.invalidAxis
        }
        guard (0..<depth).contains(copy.sourceIndex) else { throw ScalarBytePlaneCopyError.planeOutsideGeometry }
        let plane = width.multipliedReportingOverflow(by: height)
        let work = plane.partialValue.multipliedReportingOverflow(by: copy.destinationIndices.count)
        guard !plane.overflow, !work.overflow, work.partialValue <= maximumVoxelAssignments else {
            throw ScalarBytePlaneCopyError.assignmentLimitExceeded
        }
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.scalar-byte-plane-copy.v1"))
        encoder.append(sourceIdentity.digest); encoder.append(contentIdentity)
        encoder.append(copy.axis.rawValue); encoder.append(UInt64(copy.sourceIndex))
        encoder.append(UInt64(copy.destinationIndices.count))
        for (ordinal, destination) in copy.destinationIndices.enumerated() {
            if ordinal.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard (0..<depth).contains(destination) else { throw ScalarBytePlaneCopyError.planeOutsideGeometry }
            encoder.append(UInt64(destination))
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
                let u = ordinal % width, v = ordinal / width
                let source = try scalarBytePlaneOffset(axis: copy.axis, index: copy.sourceIndex, u: u, v: v)
                let target = try scalarBytePlaneOffset(axis: copy.axis, index: destination, u: u, v: v)
                bytes[target] = try storage.byte(at: source)
            }
        }
        return try editedBytes(bytes, budget: budget, operation: encoder.finalize())
    }

    private func scalarBytePlaneOffset(axis: VolumeAxis, index: Int, u: Int, v: Int) throws -> Int {
        switch axis {
        case .x: try layout.byteOffset(x: index, y: u, z: v, component: 0)
        case .y: try layout.byteOffset(x: u, y: index, z: v, component: 0)
        case .z: try layout.byteOffset(x: u, y: v, z: index, component: 0)
        case .component: throw ScalarBytePlaneCopyError.invalidAxis
        }
    }
}
