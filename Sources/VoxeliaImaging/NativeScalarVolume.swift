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

public struct NativeScalarVolume: Hashable, Sendable {
    public let storage: ImmutableByteStorage
    public let layout: ContiguousVolumeLayout
    public let byteOrder: VoxelByteOrder
    public let significantBits: SignificantBitLayout
    public let calibration: LinearCalibration
    public let polarity: ScalarPolarity
    public let storedValueExclusion: ScalarStoredValueExclusion
    public let geometry: VoxelCenterGeometry
    public let sourceIdentity: VoxeliaOpaqueIdentity
    public let contentIdentity: VoxeliaDigest

    public init(
        storage: ImmutableByteStorage,
        layout: ContiguousVolumeLayout,
        byteOrder: VoxelByteOrder,
        significantBits: SignificantBitLayout,
        calibration: LinearCalibration,
        polarity: ScalarPolarity,
        geometry: VoxelCenterGeometry,
        sourceIdentity: VoxeliaOpaqueIdentity,
        storedValueExclusion: ScalarStoredValueExclusion = .none
    ) throws {
        guard storage.count == layout.byteCount else {
            throw ImagingContractError.storageByteCountMismatch(
                expected: layout.byteCount, actual: storage.count)
        }
        guard geometry.dimensions == layout.dimensions else {
            throw ImagingContractError.geometryDimensionMismatch
        }
        guard significantBits.allocatedBits == layout.encoding.allocatedBits else {
            throw ImagingContractError.significantBitsAllocatedMismatch(
                expected: layout.encoding.allocatedBits,
                actual: significantBits.allocatedBits
            )
        }
        self.storage = storage
        self.layout = layout
        self.byteOrder = byteOrder
        self.significantBits = significantBits
        self.calibration = calibration
        self.polarity = polarity
        self.storedValueExclusion = storedValueExclusion
        self.geometry = geometry
        self.sourceIdentity = sourceIdentity
        contentIdentity = try Self.makeContentIdentity(
            storage: storage,
            layout: layout,
            byteOrder: byteOrder,
            significantBits: significantBits,
            calibration: calibration,
            polarity: polarity,
            geometry: geometry,
            storedValueExclusion: storedValueExclusion
        )
    }

    public func storedInteger(x: Int, y: Int, z: Int, component: Int = 0) throws -> Int64 {
        let offset = try layout.byteOffset(x: x, y: y, z: z, component: component)
        let raw: UInt32
        if layout.encoding.bytesPerComponent == 1 {
            raw = UInt32(try storage.byte(at: offset))
        } else if layout.encoding.bytesPerComponent == 4 {
            let first = UInt32(try storage.byte(at: offset))
            let second = UInt32(try storage.byte(at: offset + 1))
            let third = UInt32(try storage.byte(at: offset + 2))
            let fourth = UInt32(try storage.byte(at: offset + 3))
            switch byteOrder {
            case .littleEndian: raw = first | (second << 8) | (third << 16) | (fourth << 24)
            case .bigEndian: raw = (first << 24) | (second << 16) | (third << 8) | fourth
            }
        } else {
            let first = UInt32(try storage.byte(at: offset))
            let second = UInt32(try storage.byte(at: offset + 1))
            switch byteOrder {
            case .littleEndian: raw = first | (second << 8)
            case .bigEndian: raw = (first << 8) | second
            }
        }
        let shifted = raw >> UInt32(significantBits.lowBit)
        let mask = UInt32((UInt64(1) << UInt64(significantBits.bitsStored)) - 1)
        let value = shifted & mask
        guard layout.encoding.isSigned else { return Int64(value) }
        let signBit = UInt32(1) << UInt32(significantBits.bitsStored - 1)
        if value & signBit == 0 {
            return Int64(value)
        }
        return Int64(value) - (Int64(1) << Int64(significantBits.bitsStored))
    }

    public func calibratedValue(x: Int, y: Int, z: Int, component: Int = 0) throws -> Double {
        try calibration.apply(to: storedInteger(x: x, y: y, z: z, component: component))
    }

    /// Returns whether the stored sample participates in scalar reconstruction.
    /// Exclusion is evaluated on the decoded stored integer before calibration.
    public func isStoredValueIncluded(
        x: Int,
        y: Int,
        z: Int,
        component: Int = 0
    ) throws -> Bool {
        !storedValueExclusion.excludes(
            try storedInteger(x: x, y: y, z: z, component: component)
        )
    }

    /// Returns nil for an excluded stored sample. Included samples retain the
    /// existing calibrated-value contract and its finite-result refusal.
    public func calibratedIncludedValue(
        x: Int,
        y: Int,
        z: Int,
        component: Int = 0
    ) throws -> Double? {
        let stored = try storedInteger(x: x, y: y, z: z, component: component)
        guard !storedValueExclusion.excludes(stored) else { return nil }
        return try calibration.apply(to: stored)
    }

    private static func makeContentIdentity(
        storage: ImmutableByteStorage,
        layout: ContiguousVolumeLayout,
        byteOrder: VoxelByteOrder,
        significantBits: SignificantBitLayout,
        calibration: LinearCalibration,
        polarity: ScalarPolarity,
        geometry: VoxelCenterGeometry,
        storedValueExclusion: ScalarStoredValueExclusion
    ) throws -> VoxeliaDigest {
        let hasStoredValueExclusion = storedValueExclusion.lowerBound != nil
            && storedValueExclusion.upperBound != nil
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(
                hasStoredValueExclusion
                    ? "voxelia.imaging.native-scalar-volume.v2"
                    : "voxelia.imaging.native-scalar-volume.v1"
            )
        )
        encoder.append(storage.contentDigest)
        encoder.append(UInt64(layout.dimensions.x))
        encoder.append(UInt64(layout.dimensions.y))
        encoder.append(UInt64(layout.dimensions.z))
        encoder.append(layout.encoding.rawValue)
        encoder.append(UInt64(layout.componentCount))
        for component in layout.components {
            encoder.append(component.interpretation.rawValue)
        }
        encoder.append(byteOrder.rawValue)
        encoder.append(UInt64(significantBits.bitsStored))
        encoder.append(UInt64(significantBits.highBit))
        try encoder.append(calibration.slope)
        try encoder.append(calibration.intercept)
        encoder.append(polarity.rawValue)
        try append(geometry.frame.origin, to: &encoder)
        try append(geometry.frame.xAxis, to: &encoder)
        try append(geometry.frame.yAxis, to: &encoder)
        try append(geometry.frame.zAxis, to: &encoder)
        try encoder.append(geometry.spacing.x)
        try encoder.append(geometry.spacing.y)
        try encoder.append(geometry.spacing.z)
        if let lowerBound = storedValueExclusion.lowerBound,
           let upperBound = storedValueExclusion.upperBound {
            encoder.append(lowerBound)
            encoder.append(upperBound)
        }
        return encoder.finalize()
    }

    private static func append(
        _ point: FinitePoint3D,
        to encoder: inout CanonicalDigestEncoder
    ) throws {
        try encoder.append(point.x)
        try encoder.append(point.y)
        try encoder.append(point.z)
    }

    private static func append(
        _ vector: UnitVector3D,
        to encoder: inout CanonicalDigestEncoder
    ) throws {
        try encoder.append(vector.x)
        try encoder.append(vector.y)
        try encoder.append(vector.z)
    }
}
