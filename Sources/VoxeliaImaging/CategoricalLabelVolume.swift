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

/// A categorical field with full-width unsigned identifiers. No calibration,
/// interpolation, polarity or special meaning for identifier zero is implied.
/// Source-format owners must unpack bits and translate their own label semantics.
public struct CategoricalLabelVolume: Hashable, Sendable {
    public let storage: ImmutableByteStorage
    public let layout: ContiguousVolumeLayout
    public let byteOrder: VoxelByteOrder
    public let geometry: VoxelCenterGeometry
    public let sourceIdentity: VoxeliaOpaqueIdentity
    public let contentIdentity: VoxeliaDigest
    public let fieldIdentity: VoxeliaDigest

    public init(storage: ImmutableByteStorage, layout: ContiguousVolumeLayout,
                byteOrder: VoxelByteOrder, geometry: VoxelCenterGeometry,
                sourceIdentity: VoxeliaOpaqueIdentity) throws {
        guard layout.componentCount == 1, layout.components[0].interpretation == .label,
              !layout.encoding.isSigned else { throw ImagingContractError.invalidCategoricalLayout }
        guard geometry.dimensions == layout.dimensions else { throw ImagingContractError.geometryDimensionMismatch }
        guard storage.count == layout.byteCount else {
            throw ImagingContractError.storageByteCountMismatch(expected: layout.byteCount, actual: storage.count)
        }
        self.storage = storage
        self.layout = layout
        self.byteOrder = byteOrder
        self.geometry = geometry
        self.sourceIdentity = sourceIdentity
        var content = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.categorical-volume.v1"))
        content.append(storage.contentDigest)
        content.append(layout.encoding.rawValue)
        content.append(byteOrder.rawValue)
        try CategoricalGeometryIdentity.append(geometry, to: &content)
        contentIdentity = content.finalize()
        var field = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.categorical-field.v1"))
        field.append(contentIdentity)
        field.append(sourceIdentity.digest)
        fieldIdentity = field.finalize()
    }

    public func label(x: Int, y: Int, z: Int) throws -> UInt32 {
        try label(atByteOffset: layout.byteOffset(x: x, y: y, z: z))
    }

    func label(atByteOffset offset: Int) throws -> UInt32 {
        var value: UInt32 = 0
        for byte in 0..<layout.componentStrideBytes {
            let index = byteOrder == .bigEndian ? byte : layout.componentStrideBytes - 1 - byte
            value = (value << 8) | UInt32(try storage.byte(at: offset + index))
        }
        return value
    }

    /// Counts are exact integers. The caller bounds dictionary growth before
    /// any new key is inserted. Zero is counted like every other identifier.
    public func labelCounts(maximumDistinctLabels: Int) throws -> [CategoricalLabelCount] {
        guard maximumDistinctLabels >= 0 else { throw ImagingContractError.categoricalSelectionLimitExceeded }
        var counts: [UInt32: Int] = [:]
        for index in 0..<layout.voxelCount {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let identifier = try label(atByteOffset: index * layout.componentStrideBytes)
            if let count = counts[identifier] { counts[identifier] = count + 1 } else {
                guard counts.count < maximumDistinctLabels else {
                    throw ImagingContractError.categoricalSelectionLimitExceeded
                }
                counts[identifier] = 1
            }
        }
        try Task.checkCancellation()
        return counts.map { CategoricalLabelCount(identifier: $0.key, voxelCount: $0.value) }
            .sorted { $0.identifier < $1.identifier }
    }
}

public struct CategoricalLabelCount: Hashable, Sendable {
    public let identifier: UInt32
    public let voxelCount: Int
    fileprivate init(identifier: UInt32, voxelCount: Int) {
        self.identifier = identifier
        self.voxelCount = voxelCount
    }
}

/// Shared canonical geometry encoding; no frame-of-reference or unit policy.
enum CategoricalGeometryIdentity {
    static func append(_ geometry: VoxelCenterGeometry, to encoder: inout CanonicalDigestEncoder) throws {
        for extent in [geometry.dimensions.x, geometry.dimensions.y, geometry.dimensions.z] {
            encoder.append(UInt64(extent))
        }
        for value in [geometry.frame.origin.x, geometry.frame.origin.y, geometry.frame.origin.z,
                      geometry.frame.xAxis.x, geometry.frame.xAxis.y, geometry.frame.xAxis.z,
                      geometry.frame.yAxis.x, geometry.frame.yAxis.y, geometry.frame.yAxis.z,
                      geometry.frame.zAxis.x, geometry.frame.zAxis.y, geometry.frame.zAxis.z,
                      geometry.spacing.x, geometry.spacing.y, geometry.spacing.z] {
            try encoder.append(value)
        }
    }
}
