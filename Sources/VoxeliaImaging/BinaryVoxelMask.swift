// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial
import VoxeliaStorage

/// A packed binary selection on one complete voxel geometry. Independent masks
/// can overlap. Bits progress from low to high within each byte, in x-major voxel
/// order; unused high bits of the final byte must be zero. Empty masks are valid.
public struct BinaryVoxelMask: Hashable, Sendable {
    public let storage: ImmutableByteStorage
    public let geometry: VoxelCenterGeometry
    public let sourceIdentity: VoxeliaOpaqueIdentity
    public let selectedVoxelCount: Int
    public let contentIdentity: VoxeliaDigest
    public let fieldIdentity: VoxeliaDigest

    public static func packedByteCount(for dimensions: VolumeDimensions) -> Int {
        let count = dimensions.voxelCount
        return count / 8 + (count.isMultiple(of: 8) ? 0 : 1)
    }

    public init(packedBits: ImmutableByteStorage, geometry: VoxelCenterGeometry,
                sourceIdentity: VoxeliaOpaqueIdentity) throws {
        let expected = Self.packedByteCount(for: geometry.dimensions)
        guard packedBits.count == expected else {
            throw ImagingContractError.storageByteCountMismatch(expected: expected, actual: packedBits.count)
        }
        let finalMask = Self.finalByteMask(for: geometry.dimensions)
        guard try packedBits.byte(at: expected - 1) & ~finalMask == 0 else {
            throw ImagingContractError.invalidBinaryMaskPadding
        }
        var count = 0
        for index in 0..<packedBits.count {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            count += try packedBits.byte(at: index).nonzeroBitCount
        }
        try Task.checkCancellation()
        storage = packedBits
        self.geometry = geometry
        self.sourceIdentity = sourceIdentity
        selectedVoxelCount = count
        var content = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.binary-voxel-mask.v1"))
        content.append(packedBits.contentDigest)
        try CategoricalGeometryIdentity.append(geometry, to: &content)
        contentIdentity = content.finalize()
        var field = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.binary-mask-field.v1"))
        field.append(contentIdentity)
        field.append(sourceIdentity.digest)
        fieldIdentity = field.finalize()
    }

    public func contains(x: Int, y: Int, z: Int) throws -> Bool {
        let size = geometry.dimensions
        for (index, upper, axis) in [(x, size.x, VolumeAxis.x), (y, size.y, .y), (z, size.z, .z)] {
            guard index >= 0, index < upper else {
                throw ImagingContractError.indexOutOfBounds(axis: axis, index: index, upperBound: upper)
            }
        }
        let index = (z * size.y + y) * size.x + x
        return try storage.byte(at: index / 8) & (UInt8(1) << (index % 8)) != 0
    }

    /// Selects exact categorical identifiers, including zero if requested.
    /// The operation owner decides whether absent identifiers are applicable.
    public static func selecting(_ identifiers: Set<UInt32>, from source: CategoricalLabelVolume,
                                 maximumSelectedLabels: Int, budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        guard maximumSelectedLabels >= 0, identifiers.count <= maximumSelectedLabels else {
            throw ImagingContractError.categoricalSelectionLimitExceeded
        }
        let count = packedByteCount(for: source.geometry.dimensions)
        try requireBudget(count, budget: budget)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-from-labels.v1"))
        encoder.append(source.fieldIdentity)
        encoder.append(UInt64(identifiers.count))
        for identifier in identifiers.sorted() { encoder.append(UInt64(identifier)) }
        var bytes = [UInt8](repeating: 0, count: count)
        for index in 0..<source.layout.voxelCount {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let label = try source.label(atByteOffset: index * source.layout.componentStrideBytes)
            if identifiers.contains(label) { bytes[index / 8] |= UInt8(1) << (index % 8) }
        }
        return try result(bytes, geometry: source.geometry, operation: encoder.finalize(), budget: budget)
    }

    public func combining(_ other: BinaryVoxelMask, operation: BinaryMaskOperation,
                          budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        guard geometry == other.geometry else { throw ImagingContractError.maskGeometryMismatch }
        try Self.requireBudget(storage.count, budget: budget)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-algebra.v1"))
        encoder.append(fieldIdentity)
        encoder.append(other.fieldIdentity)
        encoder.append(operation.rawValue)
        var bytes = [UInt8](repeating: 0, count: storage.count)
        for index in bytes.indices {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let left = try storage.byte(at: index)
            let right = try other.storage.byte(at: index)
            switch operation {
            case .union: bytes[index] = left | right
            case .intersection: bytes[index] = left & right
            case .subtract: bytes[index] = left & ~right
            case .exclusiveOr: bytes[index] = left ^ right
            }
        }
        return try Self.result(bytes, geometry: geometry, operation: encoder.finalize(), budget: budget)
    }

    public func inverted(budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        try Self.requireBudget(storage.count, budget: budget)
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-inversion.v1"))
        encoder.append(fieldIdentity)
        var bytes = [UInt8](repeating: 0, count: storage.count)
        for index in bytes.indices {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            bytes[index] = ~(try storage.byte(at: index))
        }
        bytes[bytes.count - 1] &= Self.finalByteMask(for: geometry.dimensions)
        return try Self.result(bytes, geometry: geometry, operation: encoder.finalize(), budget: budget)
    }

    private static func finalByteMask(for dimensions: VolumeDimensions) -> UInt8 {
        let remainder = dimensions.voxelCount % 8
        return remainder == 0 ? .max : UInt8((UInt16(1) << remainder) - 1)
    }

    private static func requireBudget(_ count: Int, budget: ByteStorageBudget) throws {
        try Task.checkCancellation()
        guard count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: count, maximum: budget.maximumBytes)
        }
    }

    private static func result(_ bytes: [UInt8], geometry: VoxelCenterGeometry,
                               operation: VoxeliaDigest, budget: ByteStorageBudget) throws -> BinaryVoxelMask {
        try Task.checkCancellation()
        return try BinaryVoxelMask(packedBits: ImmutableByteStorage(adopting: bytes, budget: budget), geometry: geometry,
            sourceIdentity: VoxeliaOpaqueIdentity(domain: VoxeliaDigestDomain("voxelia.imaging.derived-mask.v1"),
                                                  canonicalPayload: operation.bytes))
    }
}

public enum BinaryMaskOperation: String, Hashable, Sendable {
    case union, intersection, subtract, exclusiveOr
}
