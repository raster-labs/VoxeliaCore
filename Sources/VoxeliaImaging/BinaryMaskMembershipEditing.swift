// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaStorage

/// An exact index-space membership assignment, independent of tools or workflow.
public struct VoxelMembershipEdit: Hashable, Sendable {
    public let voxel: VoxelSelectionSeed
    public let included: Bool

    public init(voxel: VoxelSelectionSeed, included: Bool) {
        self.voxel = voxel
        self.included = included
    }
}

public enum BinaryMaskEditingError: Error, Equatable, Sendable {
    case invalidEditLimit
    case editLimitExceeded
    case voxelOutsideGeometry
}

public enum BinaryMaskEditingRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "invalidEditLimit"), row("002", "editLimitExceeded"),
        row("003", "voxelOutsideGeometry")
    ]

    public static func identity(for error: BinaryMaskEditingError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidEditLimit: all[0]
        case .editLimitExceeded: all[1]
        case .voxelOutsideGeometry: all[2]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-MEDIT-\(suffix)", severity: .safety,
              typeName: "BinaryMaskEditingError", caseName: name)
    }
}

extension BinaryVoxelMask {
    /// Applies ordered assignments; the last assignment to a voxel wins.
    /// All coordinates and bounds are admitted before allocating one packed output.
    /// The caller owns the input edits and their storage. No per-edit scratch is retained.
    /// Empty input preserves identity and needs no output allocation or output budget.
    /// Nonempty input records its ordered provenance even when membership is unchanged.
    public func applying(_ edits: [VoxelMembershipEdit], maximumEdits: Int,
                         budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        try Task.checkCancellation()
        guard maximumEdits >= 0 else { throw BinaryMaskEditingError.invalidEditLimit }
        guard edits.count <= maximumEdits else { throw BinaryMaskEditingError.editLimitExceeded }
        guard !edits.isEmpty else { return self }
        guard storage.count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: storage.count, maximum: budget.maximumBytes)
        }
        let size = geometry.dimensions
        let operation = try membershipEditIdentity(edits)
        try Task.checkCancellation()
        var bytes = [UInt8](repeating: 0, count: storage.count)
        for index in bytes.indices {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            bytes[index] = try storage.byte(at: index)
        }
        for (index, edit) in edits.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let voxel = edit.voxel
            let flat = (voxel.z * size.y + voxel.y) * size.x + voxel.x
            let bit = UInt8(1) << (flat % 8)
            if edit.included { bytes[flat / 8] |= bit } else { bytes[flat / 8] &= ~bit }
        }
        try Task.checkCancellation()
        return try BinaryVoxelMask(packedBits: ImmutableByteStorage(adopting: bytes, budget: budget),
            geometry: geometry, sourceIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.imaging.derived-mask.v1"),
                canonicalPayload: operation.bytes))
    }

    private func membershipEditIdentity(_ edits: [VoxelMembershipEdit]) throws -> VoxeliaDigest {
        let size = geometry.dimensions
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-membership-edit.v1"))
        encoder.append(fieldIdentity)
        encoder.append(UInt64(edits.count))
        for (index, edit) in edits.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let voxel = edit.voxel
            guard voxel.x >= 0, voxel.x < size.x, voxel.y >= 0, voxel.y < size.y,
                  voxel.z >= 0, voxel.z < size.z else { throw BinaryMaskEditingError.voxelOutsideGeometry }
            encoder.append(UInt64(voxel.x))
            encoder.append(UInt64(voxel.y))
            encoder.append(UInt64(voxel.z))
            encoder.append(edit.included)
        }
        return encoder.finalize()
    }
}
