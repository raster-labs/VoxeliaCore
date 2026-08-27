// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public struct LinearCalibration: Hashable, Sendable {
    public static let identity = LinearCalibration(uncheckedSlope: 1, intercept: 0)

    public let slope: Double
    public let intercept: Double

    public init(slope: Double, intercept: Double) throws {
        guard slope.isFinite, intercept.isFinite else {
            throw ImagingContractError.nonFiniteCalibration
        }
        guard slope != 0 else {
            throw ImagingContractError.zeroCalibrationSlope
        }
        self.slope = slope == 0 ? 0 : slope
        self.intercept = intercept == 0 ? 0 : intercept
    }

    private init(uncheckedSlope slope: Double, intercept: Double) {
        self.slope = slope
        self.intercept = intercept
    }

    public func apply(to storedValue: Int64) throws -> Double {
        let result = Double(storedValue) * slope + intercept
        guard result.isFinite else {
            throw ImagingContractError.nonFiniteCalibratedValue
        }
        return result == 0 ? 0 : result
    }
}

public enum ScalarPolarity: String, CaseIterable, Hashable, Sendable {
    case lowValuesDark
    case lowValuesBright
}

public struct VoxelSpacing3D: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        self.x = try Self.validate(x, axis: .x)
        self.y = try Self.validate(y, axis: .y)
        self.z = try Self.validate(z, axis: .z)
    }

    private static func validate(_ value: Double, axis: VolumeAxis) throws -> Double {
        guard value.isFinite, value > 0 else {
            throw ImagingContractError.nonPositiveSpacing(axis: axis, value: value)
        }
        return value
    }
}

public struct VoxelCenterGeometry: Hashable, Sendable {
    public let dimensions: VolumeDimensions
    public let frame: CartesianFrame3D
    public let spacing: VoxelSpacing3D
    public let indexToWorld: AffineTransform3D

    public init(
        dimensions: VolumeDimensions,
        origin: FinitePoint3D,
        xDirection: UnitVector3D,
        yDirection: UnitVector3D,
        zDirection: UnitVector3D,
        spacing: VoxelSpacing3D,
        requiring handedness: FrameHandedness? = nil
    ) throws {
        let frame = try CartesianFrame3D(
            origin: origin,
            xAxis: xDirection,
            yAxis: yDirection,
            zAxis: zDirection,
            requiring: handedness
        )
        self.dimensions = dimensions
        self.frame = frame
        self.spacing = spacing
        indexToWorld = try AffineTransform3D(rowMajor: [
            xDirection.x * spacing.x, yDirection.x * spacing.y, zDirection.x * spacing.z, origin.x,
            xDirection.y * spacing.x, yDirection.y * spacing.y, zDirection.y * spacing.z, origin.y,
            xDirection.z * spacing.x, yDirection.z * spacing.y, zDirection.z * spacing.z, origin.z,
            0, 0, 0, 1,
        ])
        do {
            for x in [-0.5, Double(dimensions.x) - 0.5] {
                for y in [-0.5, Double(dimensions.y) - 0.5] {
                    for z in [-0.5, Double(dimensions.z) - 0.5] {
                        _ = try indexToWorld.transform(FinitePoint3D(x: x, y: y, z: z))
                    }
                }
            }
        } catch {
            throw ImagingContractError.arithmeticOverflow(field: .worldExtent)
        }
    }

    public func worldCenter(x: Int, y: Int, z: Int) throws -> FinitePoint3D {
        try validate(index: x, axis: .x, upperBound: dimensions.x)
        try validate(index: y, axis: .y, upperBound: dimensions.y)
        try validate(index: z, axis: .z, upperBound: dimensions.z)
        return try indexToWorld.transform(
            FinitePoint3D(x: Double(x), y: Double(y), z: Double(z)))
    }

    private func validate(index: Int, axis: VolumeAxis, upperBound: Int) throws {
        guard (0..<upperBound).contains(index) else {
            throw ImagingContractError.indexOutOfBounds(
                axis: axis, index: index, upperBound: upperBound)
        }
    }
}
