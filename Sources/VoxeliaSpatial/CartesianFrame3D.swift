// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public struct CartesianFrame3D: Hashable, Sendable {
    public static let orthonormalityTolerance = 1e-10

    public let origin: FinitePoint3D
    public let xAxis: UnitVector3D
    public let yAxis: UnitVector3D
    public let zAxis: UnitVector3D
    public let handedness: FrameHandedness

    public init(
        origin: FinitePoint3D,
        xAxis: UnitVector3D,
        yAxis: UnitVector3D,
        zAxis: UnitVector3D,
        requiring requiredHandedness: FrameHandedness? = nil
    ) throws {
        let xy = xAxis.x * yAxis.x + xAxis.y * yAxis.y + xAxis.z * yAxis.z
        let xz = xAxis.x * zAxis.x + xAxis.y * zAxis.y + xAxis.z * zAxis.z
        let yz = yAxis.x * zAxis.x + yAxis.y * zAxis.y + yAxis.z * zAxis.z
        let crossX = xAxis.y * yAxis.z - xAxis.z * yAxis.y
        let crossY = xAxis.z * yAxis.x - xAxis.x * yAxis.z
        let crossZ = xAxis.x * yAxis.y - xAxis.y * yAxis.x
        let triple = crossX * zAxis.x + crossY * zAxis.y + crossZ * zAxis.z
        let tolerance = Self.orthonormalityTolerance
        guard abs(xy) <= tolerance,
              abs(xz) <= tolerance,
              abs(yz) <= tolerance,
              abs(abs(triple) - 1) <= tolerance else {
            throw SpatialContractError.nonOrthonormalFrame
        }
        let handedness: FrameHandedness = triple >= 0 ? .rightHanded : .leftHanded
        if let requiredHandedness, requiredHandedness != handedness {
            throw SpatialContractError.unexpectedHandedness(
                expected: requiredHandedness,
                actual: handedness
            )
        }
        self.origin = origin
        self.xAxis = xAxis
        self.yAxis = yAxis
        self.zAxis = zAxis
        self.handedness = handedness
    }
}
