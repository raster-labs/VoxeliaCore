// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif
import VoxeliaSpatial

public enum PlanarRegionProjectionError: String, Error, Sendable {
    case maskRequiresMembership = "VOX-PRP-001"
    case pointLimitExceeded = "VOX-PRP-002"
    case invalidEllipseTransform = "VOX-PRP-003"
}

/// Vector presentation of an admitted planar region. Ellipses retain an exact
/// affine image of the unit circle, rather than a bounding box or tessellation.
/// Coordinates are output-raster pixel centres; no UI placement is inferred.
public enum PlanarRegionProjection: Sendable {
    case polygon([FinitePoint2D])
    case ellipse(AffineTransform3D)

    /// Inclusive rectangle intersection. Affine ellipse queries test the exact
    /// unit disk after inverse transformation, including boundary-only contact.
    public func intersects(_ query: PlanarRectangleQuery, maximumPointCount: Int) throws -> Bool {
        try Task.checkCancellation()
        switch self {
        case .polygon(let points):
            return try query.intersects(points, closed: true, maximumPointCount: maximumPointCount)
        case .ellipse(let transform):
            guard maximumPointCount >= 4 else { throw PlanarRegionProjectionError.pointLimitExceeded }
            let matrix = transform.rowMajor
            guard matrix[2] == 0, matrix[6] == 0, matrix[8] == 0, matrix[9] == 0,
                  matrix[10] == 1, matrix[11] == 0 else {
                throw PlanarRegionProjectionError.invalidEllipseTransform
            }
            let centre = try transform.transform(FinitePoint3D(x: 0, y: 0, z: 0))
            if centre.x >= query.minimum.x, centre.x <= query.maximum.x,
               centre.y >= query.minimum.y, centre.y <= query.maximum.y { return true }
            let inverse = try transform.inverted()
            let corners = try [FinitePoint3D(x: query.minimum.x, y: query.minimum.y, z: 0),
                FinitePoint3D(x: query.maximum.x, y: query.minimum.y, z: 0),
                FinitePoint3D(x: query.maximum.x, y: query.maximum.y, z: 0),
                FinitePoint3D(x: query.minimum.x, y: query.maximum.y, z: 0)].map { try inverse.transform($0) }
            for index in corners.indices {
                try Task.checkCancellation()
                let first = corners[index], last = corners[(index + 1) % corners.count]
                let origin = try FiniteVector3D(x: first.x, y: first.y, z: 0)
                if try origin.dot(origin) <= 1 { return true }
                let direction = try first.displacement(to: last)
                let lengthSquared = try direction.dot(direction)
                if lengthSquared == 0 { continue }
                let numerator = -(try origin.dot(direction))
                let fraction = numerator <= 0 ? 0 : (numerator >= lengthSquared ? 1 : numerator / lengthSquared)
                let nearest = try first.adding(direction.scaled(by: fraction))
                let vector = try FiniteVector3D(x: nearest.x, y: nearest.y, z: 0)
                if try vector.dot(vector) <= 1 { return true }
            }
            return false
        }
    }

    static func ellipse(center: FinitePoint2D, radiusColumn: Double, radiusRow: Double,
                        viewport: ScalarPlaneContinuousViewport) throws -> Self {
        let centre = try viewport.viewportPosition(for: center)
        let column = try viewport.viewportPosition(for: .init(x: center.x + radiusColumn, y: center.y))
        let row = try viewport.viewportPosition(for: .init(x: center.x, y: center.y + radiusRow))
        return try .ellipse(.init(rowMajor: [column.x - centre.x, row.x - centre.x, 0, centre.x,
            column.y - centre.y, row.y - centre.y, 0, centre.y,
            0, 0, 1, 0, 0, 0, 0, 1]))
    }
}
