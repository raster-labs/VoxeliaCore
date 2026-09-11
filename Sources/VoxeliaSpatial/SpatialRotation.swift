// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

import Foundation

extension FiniteVector3D {
    /// Right-hand-rule rotation in radians about an explicit unit axis. This is
    /// the shared checked Rodrigues kernel used by the existing parallel camera.
    /// No axis convention, angle clamp or cardinal-angle snapping is selected.
    /// Nonfinite angles or unrepresentable intermediate/output values refuse.
    public func rotated(around axis: UnitVector3D, angleRadians: Double) throws -> Self {
        let angle = try canonicalFinite(angleRadians, field: .transformedDirection)
        if angle == 0 { return self }
        let sinePart = try axis.vector.cross(self).scaled(by: sin(angle))
        let cosinePart = try scaled(by: cos(angle))
        let axialPart = try axis.vector.scaled(by: axis.vector.dot(self) * (1 - cos(angle)))
        return try Self(x: cosinePart.x + sinePart.x + axialPart.x,
            y: cosinePart.y + sinePart.y + axialPart.y, z: cosinePart.z + sinePart.z + axialPart.z)
    }
}

extension CartesianFrame3D {
    /// Rotate all three axes about an explicit world-space direction, retaining
    /// the origin and handedness. This rotates orientation, not a point about a
    /// pivot. Callers retain source framing, translation, units and active state.
    public func rotatingAxes(around axis: UnitVector3D, angleRadians: Double) throws -> Self {
        let angle = try canonicalFinite(angleRadians, field: .transformedDirection)
        if angle == 0 { return self }
        return try Self(origin: origin,
            xAxis: xAxis.vector.rotated(around: axis, angleRadians: angle).normalized(),
            yAxis: yAxis.vector.rotated(around: axis, angleRadians: angle).normalized(),
            zAxis: zAxis.vector.rotated(around: axis, angleRadians: angle).normalized(),
            requiring: handedness)
    }
}
