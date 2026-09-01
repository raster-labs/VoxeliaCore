// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("PH02 voxel-centre geometry")
struct VoxelCenterGeometryTests {
    @Test("anisotropic translated geometry maps integer indices to voxel centres")
    func anisotropicTranslatedGeometry() throws {
        let geometry = try makeGeometry(
            dimensions: VolumeDimensions(x: 3, y: 4, z: 5),
            origin: FinitePoint3D(x: 10, y: -20, z: 30),
            x: UnitVector3D(x: 1, y: 0, z: 0),
            y: UnitVector3D(x: 0, y: 1, z: 0),
            z: UnitVector3D(x: 0, y: 0, z: 1),
            spacing: VoxelSpacing3D(x: 0.5, y: 2, z: 3)
        )
        let world = try geometry.worldCenter(x: 2, y: 3, z: 4)
        let expected = try FinitePoint3D(x: 11, y: -14, z: 42)
        #expect(world == expected)
        #expect(geometry.frame.handedness == .rightHanded)
    }

    @Test("oblique directions preserve explicit handedness")
    func obliqueHandedness() throws {
        let rootHalf = 1 / 2.0.squareRoot()
        let geometry = try makeGeometry(
            dimensions: VolumeDimensions(x: 2, y: 2, z: 2),
            origin: FinitePoint3D(x: 0, y: 0, z: 0),
            x: UnitVector3D(x: rootHalf, y: rootHalf, z: 0),
            y: UnitVector3D(x: -rootHalf, y: rootHalf, z: 0),
            z: UnitVector3D(x: 0, y: 0, z: 1),
            spacing: VoxelSpacing3D(x: 0.7, y: 1.1, z: 2.3)
        )
        #expect(geometry.frame.handedness == .rightHanded)
        let world = try geometry.worldCenter(x: 1, y: 0, z: 0)
        #expect(abs(world.x - rootHalf * 0.7) < 1e-15)
        #expect(abs(world.y - rootHalf * 0.7) < 1e-15)
    }

    private func makeGeometry(
        dimensions: VolumeDimensions,
        origin: FinitePoint3D,
        x: UnitVector3D,
        y: UnitVector3D,
        z: UnitVector3D,
        spacing: VoxelSpacing3D
    ) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(
            dimensions: dimensions,
            origin: origin,
            xDirection: x,
            yDirection: y,
            zDirection: z,
            spacing: spacing,
            requiring: .rightHanded
        )
    }
}

@Suite("PH02 native scalar volume")
struct NativeScalarVolumeTests {
    @Test("signed and unsigned eight-bit extrema round-trip exactly")
    func eightBitExtrema() throws {
        let unsigned = try makeVolume(bytes: [0, 255], encoding: .unsignedInteger8)
        #expect(try unsigned.storedInteger(x: 0, y: 0, z: 0) == 0)
        #expect(try unsigned.storedInteger(x: 1, y: 0, z: 0) == 255)
        let signed = try makeVolume(bytes: [0x80, 0x7F], encoding: .signedInteger8)
        #expect(try signed.storedInteger(x: 0, y: 0, z: 0) == -128)
        #expect(try signed.storedInteger(x: 1, y: 0, z: 0) == 127)
    }

    @Test("sixteen-bit extrema preserve explicit byte order")
    func sixteenBitExtremaAndByteOrder() throws {
        let signed = try makeVolume(
            bytes: [0x00, 0x80, 0xFF, 0x7F],
            encoding: .signedInteger16,
            byteOrder: .littleEndian
        )
        #expect(try signed.storedInteger(x: 0, y: 0, z: 0) == -32_768)
        #expect(try signed.storedInteger(x: 1, y: 0, z: 0) == 32_767)
        let unsigned = try makeVolume(
            bytes: [0x00, 0x00, 0xFF, 0xFF],
            encoding: .unsignedInteger16,
            byteOrder: .bigEndian
        )
        #expect(try unsigned.storedInteger(x: 0, y: 0, z: 0) == 0)
        #expect(try unsigned.storedInteger(x: 1, y: 0, z: 0) == 65_535)
    }

    @Test("significant bits and high bit are applied before sign extension")
    func significantBits() throws {
        let unsigned = try makeVolume(
            bytes: [0xC0, 0xAB, 0xF0, 0xFF],
            encoding: .unsignedInteger16,
            significantBits: SignificantBitLayout(bitsStored: 12, highBit: 15, allocatedBits: 16)
        )
        #expect(try unsigned.storedInteger(x: 0, y: 0, z: 0) == 0xABC)
        #expect(try unsigned.storedInteger(x: 1, y: 0, z: 0) == 0xFFF)
        let signed = try makeVolume(
            bytes: [0xF0, 0xFF],
            encoding: .signedInteger16,
            significantBits: SignificantBitLayout(bitsStored: 12, highBit: 15, allocatedBits: 16),
            dimensions: VolumeDimensions(x: 1, y: 1, z: 1)
        )
        #expect(try signed.storedInteger(x: 0, y: 0, z: 0) == -1)
    }

    @Test("calibration and polarity remain separate metadata")
    func calibrationAndPolarity() throws {
        let volume = try makeVolume(
            bytes: [10, 20],
            encoding: .unsignedInteger8,
            calibration: LinearCalibration(slope: 2.5, intercept: -1024),
            polarity: .lowValuesBright
        )
        #expect(try volume.calibratedValue(x: 1, y: 0, z: 0) == -974)
        #expect(volume.polarity == .lowValuesBright)
        #expect(try volume.storedInteger(x: 1, y: 0, z: 0) == 20)
    }

    @Test("calibration refuses a non-finite result")
    func calibrationOverflowRefusal() throws {
        let volume = try makeVolume(
            bytes: [255],
            encoding: .unsignedInteger8,
            dimensions: VolumeDimensions(x: 1, y: 1, z: 1),
            calibration: LinearCalibration(
                slope: Double.greatestFiniteMagnitude,
                intercept: 0
            )
        )
        #expect(throws: ImagingContractError.nonFiniteCalibratedValue) {
            try volume.calibratedValue(x: 0, y: 0, z: 0)
        }
    }

    @Test("stored-value exclusion is evaluated before calibration")
    func storedValueExclusionBeforeCalibration() throws {
        let volume = try makeVolume(
            bytes: [255],
            encoding: .unsignedInteger8,
            dimensions: VolumeDimensions(x: 1, y: 1, z: 1),
            calibration: LinearCalibration(
                slope: Double.greatestFiniteMagnitude,
                intercept: 0
            ),
            storedValueExclusion: ScalarStoredValueExclusion(
                inclusiveLowerBound: 255,
                upperBound: 255
            )
        )
        #expect(try volume.isStoredValueIncluded(x: 0, y: 0, z: 0) == false)
        #expect(try volume.calibratedIncludedValue(x: 0, y: 0, z: 0) == nil)
        #expect(throws: ImagingContractError.nonFiniteCalibratedValue) {
            try volume.calibratedValue(x: 0, y: 0, z: 0)
        }
    }

    @Test("component interpretation participates in content identity")
    func componentMetadataIdentity() throws {
        let dimensions = try VolumeDimensions(x: 1, y: 1, z: 1)
        func volume(_ interpretation: VolumeComponentInterpretation) throws -> NativeScalarVolume {
            let layout = try ContiguousVolumeLayout(
                dimensions: dimensions,
                encoding: .unsignedInteger8,
                components: [VolumeComponentMetadata(interpretation: interpretation)]
            )
            return try NativeScalarVolume(
                storage: ImmutableByteStorage(
                    copying: [7], budget: ByteStorageBudget(maximumBytes: 1)),
                layout: layout,
                byteOrder: .littleEndian,
                significantBits: .fullWidth(for: .unsignedInteger8),
                calibration: .identity,
                polarity: .lowValuesDark,
                geometry: identityGeometry(dimensions: dimensions),
                sourceIdentity: syntheticIdentity([1])
            )
        }
        #expect(try volume(.scalar).contentIdentity != volume(.label).contentIdentity)
    }

    @Test("construction validates all physical volume boundaries")
    func physicalExtentOverflowRefusal() throws {
        #expect(throws: ImagingContractError.arithmeticOverflow(field: .worldExtent)) {
            try VoxelCenterGeometry(
                dimensions: VolumeDimensions(x: Int.max, y: 1, z: 1),
                origin: FinitePoint3D(x: 0, y: 0, z: 0),
                xDirection: UnitVector3D(x: 1, y: 0, z: 0),
                yDirection: UnitVector3D(x: 0, y: 1, z: 0),
                zDirection: UnitVector3D(x: 0, y: 0, z: 1),
                spacing: VoxelSpacing3D(
                    x: 1e290,
                    y: 1e290,
                    z: 1e290
                ),
                requiring: .rightHanded
            )
        }
    }

    @Test("construction refuses mismatched storage and geometry transactionally")
    func transactionalConstruction() throws {
        let dimensions = try VolumeDimensions(x: 2, y: 1, z: 1)
        let layout = try ContiguousVolumeLayout(
            dimensions: dimensions,
            encoding: .unsignedInteger8,
            componentCount: 1
        )
        let storage = try ImmutableByteStorage(
            copying: [0], budget: ByteStorageBudget(maximumBytes: 1))
        let geometry = try identityGeometry(dimensions: dimensions)
        #expect(throws: ImagingContractError.storageByteCountMismatch(expected: 2, actual: 1)) {
            try NativeScalarVolume(
                storage: storage,
                layout: layout,
                byteOrder: .littleEndian,
                significantBits: SignificantBitLayout.fullWidth(for: .unsignedInteger8),
                calibration: .identity,
                polarity: .lowValuesDark,
                geometry: geometry,
                sourceIdentity: syntheticIdentity([1])
            )
        }
    }

    @Test("indices outside the declared volume refuse")
    func indexRefusal() throws {
        let volume = try makeVolume(bytes: [0, 1], encoding: .unsignedInteger8)
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .x, index: 2, upperBound: 2)) {
            try volume.storedInteger(x: 2, y: 0, z: 0)
        }
    }

    @Test("content identity changes with bytes or semantic metadata but not source labels")
    func contentIdentitySensitivity() throws {
        let first = try makeVolume(bytes: [0, 1], encoding: .unsignedInteger8)
        let repeated = try makeVolume(bytes: [0, 1], encoding: .unsignedInteger8)
        let changedBytes = try makeVolume(bytes: [0, 2], encoding: .unsignedInteger8)
        let changedPolarity = try makeVolume(
            bytes: [0, 1], encoding: .unsignedInteger8, polarity: .lowValuesBright)
        #expect(first.contentIdentity == repeated.contentIdentity)
        #expect(first.contentIdentity != changedBytes.contentIdentity)
        #expect(first.contentIdentity != changedPolarity.contentIdentity)
    }

    @Test("exclusion changes content identity while the none default remains compatible")
    func storedValueExclusionIdentity() throws {
        let implicitNone = try makeVolume(bytes: [0, 1], encoding: .unsignedInteger8)
        let explicitNone = try makeVolume(
            bytes: [0, 1],
            encoding: .unsignedInteger8,
            storedValueExclusion: .none
        )
        let excludedZero = try makeVolume(
            bytes: [0, 1],
            encoding: .unsignedInteger8,
            storedValueExclusion: ScalarStoredValueExclusion(
                inclusiveLowerBound: 0,
                upperBound: 0
            )
        )
        #expect(implicitNone.contentIdentity == explicitNone.contentIdentity)
        #expect(implicitNone.contentIdentity != excludedZero.contentIdentity)
    }

    private func makeVolume(
        bytes: [UInt8],
        encoding: NativeScalarEncoding,
        byteOrder: VoxelByteOrder = .littleEndian,
        significantBits: SignificantBitLayout? = nil,
        dimensions: VolumeDimensions? = nil,
        calibration: LinearCalibration = .identity,
        polarity: ScalarPolarity = .lowValuesDark,
        storedValueExclusion: ScalarStoredValueExclusion = .none
    ) throws -> NativeScalarVolume {
        let dimensions = try dimensions ?? VolumeDimensions(x: 2, y: 1, z: 1)
        let layout = try ContiguousVolumeLayout(
            dimensions: dimensions, encoding: encoding, componentCount: 1)
        return try NativeScalarVolume(
            storage: ImmutableByteStorage(
                copying: bytes,
                budget: ByteStorageBudget(maximumBytes: bytes.count)
            ),
            layout: layout,
            byteOrder: byteOrder,
            significantBits: significantBits ?? .fullWidth(for: encoding),
            calibration: calibration,
            polarity: polarity,
            geometry: identityGeometry(dimensions: dimensions),
            sourceIdentity: syntheticIdentity([1, 2, 3]),
            storedValueExclusion: storedValueExclusion
        )
    }

    private func identityGeometry(dimensions: VolumeDimensions) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(
            dimensions: dimensions,
            origin: FinitePoint3D(x: 0, y: 0, z: 0),
            xDirection: UnitVector3D(x: 1, y: 0, z: 0),
            yDirection: UnitVector3D(x: 0, y: 1, z: 0),
            zDirection: UnitVector3D(x: 0, y: 0, z: 1),
            spacing: VoxelSpacing3D(x: 1, y: 1, z: 1),
            requiring: .rightHanded
        )
    }

    private func syntheticIdentity(_ bytes: [UInt8]) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain("voxelia.validation.synthetic-volume.v1"),
            canonicalPayload: bytes
        )
    }
}
