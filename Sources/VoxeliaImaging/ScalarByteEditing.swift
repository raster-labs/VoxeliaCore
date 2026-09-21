// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import VoxeliaCore
import VoxeliaStorage

/// Exact stored-byte assignment. Domain meaning and assessment belong to callers.
public struct VoxelByteEdit: Hashable, Sendable {
    public let voxel: VoxelSelectionSeed
    public let value: UInt8

    public init(voxel: VoxelSelectionSeed, value: UInt8) {
        self.voxel = voxel
        self.value = value
    }
}

public enum ScalarByteEditingError: Error, Equatable, Sendable {
    case unsupportedRepresentation
    case invalidEditLimit
    case editLimitExceeded
    case voxelOutsideGeometry
}

public enum ScalarByteEditingRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "unsupportedRepresentation"), row("002", "invalidEditLimit"),
        row("003", "editLimitExceeded"), row("004", "voxelOutsideGeometry")
    ]

    public static func identity(for error: ScalarByteEditingError) -> VoxeliaRefusalIdentity {
        switch error {
        case .unsupportedRepresentation: all[0]
        case .invalidEditLimit: all[1]
        case .editLimitExceeded: all[2]
        case .voxelOutsideGeometry: all[3]
        }
    }

    private static func row(_ suffix: String, _ name: String) -> VoxeliaRefusalIdentity {
        .init(code: "VOX-BEDIT-\(suffix)", severity: .safety,
              typeName: "ScalarByteEditingError", caseName: name)
    }
}

extension NativeScalarVolume {
    /// Last assignment wins. Validates all coordinates before allocating one
    /// output byte buffer; caller-owned edits are outside the output budget.
    /// Empty edits return the original. Nonempty no-ops retain distinct provenance.
    /// Calibration, exclusion, polarity and geometry are preserved, not applied.
    public func applying(_ edits: [VoxelByteEdit], maximumEdits: Int,
                         budget: ByteStorageBudget) throws -> NativeScalarVolume {
        try Task.checkCancellation()
        guard maximumEdits >= 0 else { throw ScalarByteEditingError.invalidEditLimit }
        guard edits.count <= maximumEdits else { throw ScalarByteEditingError.editLimitExceeded }
        try requireEditableBytes()
        guard !edits.isEmpty else { return self }
        guard storage.count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: storage.count, maximum: budget.maximumBytes)
        }
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.scalar-byte-edit.v1"))
        encoder.append(sourceIdentity.digest)
        encoder.append(contentIdentity)
        encoder.append(UInt64(edits.count))
        let size = geometry.dimensions
        for (index, edit) in edits.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let voxel = edit.voxel
            guard voxel.x >= 0, voxel.x < size.x, voxel.y >= 0, voxel.y < size.y,
                  voxel.z >= 0, voxel.z < size.z else { throw ScalarByteEditingError.voxelOutsideGeometry }
            encoder.append(UInt64(voxel.x)); encoder.append(UInt64(voxel.y)); encoder.append(UInt64(voxel.z))
            encoder.append(UInt64(edit.value))
        }
        try Task.checkCancellation()
        var bytes = [UInt8](repeating: 0, count: storage.count)
        for index in bytes.indices {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            bytes[index] = try storage.byte(at: index)
        }
        for (index, edit) in edits.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            bytes[try layout.byteOffset(x: edit.voxel.x, y: edit.voxel.y, z: edit.voxel.z, component: 0)] = edit.value
        }
        try Task.checkCancellation()
        return try editedBytes(bytes, budget: budget, operation: encoder.finalize())
    }

    func requireEditableBytes() throws {
        guard layout.encoding == .unsignedInteger8, layout.components == [.scalar],
              significantBits == .fullWidth(for: .unsignedInteger8) else {
            throw ScalarByteEditingError.unsupportedRepresentation
        }
    }

    func editedBytes(_ bytes: [UInt8], budget: ByteStorageBudget, operation: VoxeliaDigest) throws -> NativeScalarVolume {
        try Task.checkCancellation()
        let result = try NativeScalarVolume(storage: .init(adopting: bytes, budget: budget),
            layout: layout, byteOrder: byteOrder, significantBits: significantBits,
            calibration: calibration, polarity: polarity, geometry: geometry,
            sourceIdentity: .init(domain: .init("voxelia.imaging.derived-byte-volume.v1"),
                canonicalPayload: operation.bytes), storedValueExclusion: storedValueExclusion)
        try Task.checkCancellation()
        return result
    }
}
