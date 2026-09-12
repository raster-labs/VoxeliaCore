// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

extension CartesianFrame3D {
    /// Right-handed frame with z along the supplied tangent and x toward the
    /// perpendicular projection of an explicit reference. No reference axis is
    /// inferred. Parallel or numerically undefined references refuse; there is
    /// no replacement direction or angular tolerance for selecting a fallback.
    public init(origin: FinitePoint3D, tangent: UnitVector3D,
                transverseReference: UnitVector3D) throws {
        let normal = try transverseUnitDirection(transverseReference.vector, to: tangent)
        let binormal = try tangent.vector.cross(normal.vector).normalized()
        let correctedNormal = try binormal.vector.cross(tangent.vector).normalized()
        try self.init(origin: origin, xAxis: correctedNormal, yAxis: binormal,
                      zAxis: tangent, requiring: .rightHanded)
    }
}

/// Shared projection used by path transport and explicit frame seeds.
func transverseUnitDirection(_ vector: FiniteVector3D, to tangent: UnitVector3D) throws -> UnitVector3D {
    // An identical oblique unit direction can have dot(t, t) != 1 after
    // rounding. Refuse parallelism before that residual can select a frame.
    guard try tangent.vector.cross(vector).magnitude() > 0 else {
        throw SpatialPathRefusal.ambiguousTransport
    }
    let along = try vector.dot(tangent.vector)
    let projected = try FiniteVector3D(x: vector.x - along * tangent.x,
        y: vector.y - along * tangent.y, z: vector.z - along * tangent.z)
    guard try projected.magnitude() > 0 else { throw SpatialPathRefusal.ambiguousTransport }
    return try projected.normalized()
}
