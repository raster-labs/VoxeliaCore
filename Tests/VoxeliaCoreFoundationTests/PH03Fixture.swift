// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaCPU
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

enum PH03Fixture {
    static func volume(
        dimensions tuple: (Int, Int, Int),
        values: [UInt8],
        interpretation: VolumeComponentInterpretation = .scalar,
        storedValueExclusion: ScalarStoredValueExclusion = .none
    ) throws -> NativeScalarVolume {
        try volume(
            dimensions: VolumeDimensions(x: tuple.0, y: tuple.1, z: tuple.2),
            values: values,
            interpretation: interpretation,
            storedValueExclusion: storedValueExclusion
        )
    }

    static func volume(
        dimensions: VolumeDimensions,
        values: [UInt8],
        origin: FinitePoint3D? = nil,
        spacing: VoxelSpacing3D? = nil,
        interpretation: VolumeComponentInterpretation = .scalar,
        storedValueExclusion: ScalarStoredValueExclusion = .none
    ) throws -> NativeScalarVolume {
        let layout = try ContiguousVolumeLayout(
            dimensions: dimensions,
            encoding: .unsignedInteger8,
            components: [.init(interpretation: interpretation)]
        )
        let geometry = try VoxelCenterGeometry(
            dimensions: dimensions,
            origin: origin ?? FinitePoint3D(x: 0, y: 0, z: 0),
            xDirection: UnitVector3D(x: 1, y: 0, z: 0),
            yDirection: UnitVector3D(x: 0, y: 1, z: 0),
            zDirection: UnitVector3D(x: 0, y: 0, z: 1),
            spacing: spacing ?? VoxelSpacing3D(x: 1, y: 1, z: 1),
            requiring: .rightHanded
        )
        return try NativeScalarVolume(
            storage: ImmutableByteStorage(
                copying: values,
                budget: ByteStorageBudget(maximumBytes: values.count)
            ),
            layout: layout,
            byteOrder: .littleEndian,
            significantBits: .fullWidth(for: .unsignedInteger8),
            calibration: .identity,
            polarity: .lowValuesDark,
            geometry: geometry,
            sourceIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.validation.ph03-synthetic.v1"),
                canonicalPayload: values
            ),
            storedValueExclusion: storedValueExclusion
        )
    }

    static func transfer(
        low: (Double, Double, Double, Double, Double),
        high: (Double, Double, Double, Double, Double)
    ) throws -> ReferenceTransferFunction {
        try ReferenceTransferFunction(controlPoints: [
            ReferenceTransferControlPoint(
                scalar: low.0,
                value: ReferenceRGBA(
                    red: low.1, green: low.2, blue: low.3, opacity: low.4
                )
            ),
            ReferenceTransferControlPoint(
                scalar: high.0,
                value: ReferenceRGBA(
                    red: high.1, green: high.2, blue: high.3, opacity: high.4
                )
            ),
        ])
    }

    static func ray(x: Double, y: Double, length: Double) throws -> FiniteRaySegment3D {
        try FiniteRaySegment3D(
            start: FinitePoint3D(x: x, y: y, z: -0.5),
            direction: UnitVector3D(x: 0, y: 0, z: 1),
            length: length
        )
    }
}
