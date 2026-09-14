// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

import Foundation

public struct PolylineFrameStation3D: Hashable, Sendable {
    public let distance: Double
    /// x is the transported normal, y = tangent cross normal, z is tangent.
    public let frame: CartesianFrame3D
}

/// Discrete minimal-rotation transport between central-difference tangents at
/// bounded arc stations. The caller supplies an initial reference direction;
/// its perpendicular projection fixes the initial roll. No anatomical axis or
/// source-volume convention is inferred. Exact reversal is ambiguous and
/// refuses. Closed paths do not force the last frame to the first: geometric
/// transport around a spatial loop may accumulate roll.
public struct PolylineFrameField3D: Hashable, Sendable {
    public let stations: [PolylineFrameStation3D]
    public let length: Double

    public init(path: Polyline3D, maximumSpacing: Double, maximumStationCount: Int,
                initialNormal: UnitVector3D) throws {
        let samples = try path.stations(maximumSpacing: maximumSpacing, maximumStationCount: maximumStationCount)
        try self.init(path: path, samples: samples, initialNormal: initialNormal)
    }

    /// Transports frames at exactly the requested endpoint-inclusive arc count.
    /// Both count and spacing entry points use the same frame construction.
    public init(path: Polyline3D, stationCount: Int, maximumStationCount: Int,
                initialNormal: UnitVector3D) throws {
        let samples = try path.stations(count: stationCount, maximumStationCount: maximumStationCount)
        try self.init(path: path, samples: samples, initialNormal: initialNormal)
    }

    private init(path: Polyline3D, samples: [PolylineStation3D], initialNormal: UnitVector3D) throws {
        var output: [PolylineFrameStation3D] = []
        output.reserveCapacity(samples.count)
        for index in samples.indices {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let before = samples[max(0, index - 1)].point
            let after = samples[min(samples.count - 1, index + 1)].point
            let displacement = try before.displacement(to: after)
            guard try displacement.magnitude() > 0 else { throw SpatialPathRefusal.degenerateTangent }
            let tangent = try displacement.normalized()
            let normal: UnitVector3D
            if let previous = output.last?.frame {
                normal = try Self.transport(previous.xAxis, from: previous.zAxis, to: tangent)
            } else {
                normal = try Self.perpendicular(initialNormal.vector, to: tangent)
            }
            let binormal = try tangent.vector.cross(normal.vector).normalized()
            // Reorthogonalize only the generated frame, never source geometry.
            let correctedNormal = try binormal.vector.cross(tangent.vector).normalized()
            let frame = try CartesianFrame3D(origin: samples[index].point,
                xAxis: correctedNormal, yAxis: binormal, zAxis: tangent, requiring: .rightHanded)
            output.append(.init(distance: samples[index].distance, frame: frame))
        }
        try Task.checkCancellation()
        stations = output
        length = path.length
    }

    private static func transport(_ normal: UnitVector3D, from previous: UnitVector3D,
                                  to tangent: UnitVector3D) throws -> UnitVector3D {
        let cross = try previous.vector.cross(tangent.vector)
        let sine = try cross.magnitude()
        let cosine = try previous.vector.dot(tangent.vector)
        if sine == 0 {
            guard cosine > 0 else { throw SpatialPathRefusal.ambiguousTransport }
            return try perpendicular(normal.vector, to: tangent)
        }
        let rotated = try normal.vector.rotated(around: cross.normalized(), angleRadians: atan2(sine, cosine))
        return try perpendicular(rotated, to: tangent)
    }

    private static func perpendicular(_ vector: FiniteVector3D, to tangent: UnitVector3D) throws -> UnitVector3D {
        try transverseUnitDirection(vector, to: tangent)
    }
}
