// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

public enum RenderVolumeClippingError: Error, Equatable, Sendable {
    case capacityExceeded
}

/// Bounded conjunctive geometric sample selection. This is presentation state,
/// not a segmented source, anatomical model or calibration transform. Every cut
/// is expressed in the volume's world coordinates and remains fixed on orbit.
public struct RenderVolumeClipping: Hashable, Sendable {
    public static let maximumHalfSpaces = 6
    public static let maximumPrisms = 4
    public static let maximumVerticesPerPrism = 64

    public let halfSpaces: [HalfSpace3D]
    public let prisms: [PolygonalPrism3D]
    public let contentIdentity: VoxeliaDigest
    public var isEmpty: Bool { halfSpaces.isEmpty && prisms.isEmpty }

    public init(halfSpaces: [HalfSpace3D] = [], prisms: [PolygonalPrism3D] = []) throws {
        guard halfSpaces.count <= Self.maximumHalfSpaces, prisms.count <= Self.maximumPrisms,
              prisms.allSatisfy({ $0.polygon.vertices.count <= Self.maximumVerticesPerPrism }) else {
            throw RenderVolumeClippingError.capacityExceeded
        }
        self.halfSpaces = halfSpaces
        self.prisms = prisms
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.rendering.volume-clipping.v1"))
        encoder.append(UInt64(halfSpaces.count))
        for plane in halfSpaces {
            try Self.append([plane.point.x, plane.point.y, plane.point.z,
                             plane.normal.x, plane.normal.y, plane.normal.z, plane.boundaryTolerance], to: &encoder)
            encoder.append(plane.keepsPositive ? UInt64(1) : UInt64(0))
        }
        encoder.append(UInt64(prisms.count))
        for prism in prisms {
            let frame = prism.frame
            try Self.append([frame.origin.x, frame.origin.y, frame.origin.z,
                             frame.xAxis.x, frame.xAxis.y, frame.xAxis.z,
                             frame.yAxis.x, frame.yAxis.y, frame.yAxis.z,
                             frame.zAxis.x, frame.zAxis.y, frame.zAxis.z,
                             prism.polygon.boundaryTolerance], to: &encoder)
            encoder.append(prism.removesInside ? UInt64(1) : UInt64(0))
            encoder.append(UInt64(prism.polygon.vertices.count))
            for vertex in prism.polygon.vertices { try Self.append([vertex.x, vertex.y], to: &encoder) }
        }
        contentIdentity = encoder.finalize()
    }

    public func contains(_ point: FinitePoint3D) throws -> Bool {
        for plane in halfSpaces where try !plane.contains(point) { return false }
        for prism in prisms where try !prism.contains(point) { return false }
        return true
    }

    private static func append(_ values: [Double], to encoder: inout CanonicalDigestEncoder) throws {
        for value in values { try encoder.append(value) }
    }
}
