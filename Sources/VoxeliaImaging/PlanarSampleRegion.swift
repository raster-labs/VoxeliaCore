// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// Closed membership in grid column/row coordinates. The geometric area is in
/// squared grid units, not a pixel count or an assertion of physical calibration.
/// Rectangle and freehand regions use the same validated simple-polygon contract.
public struct PlanarSampleRegion: Hashable, Sendable {
    private enum Shape: Hashable, Sendable {
        case ellipse(FinitePoint2D, Double, Double)
        case polygon(SimplePolygon2D)
        case mask(PlanarBinaryMask)
    }
    private let shape: Shape
    public let minimum: FinitePoint2D
    public let maximum: FinitePoint2D
    public let areaInGridUnits: Double
    public let boundaryTestCost: Int
    public let contentIdentity: VoxeliaDigest

    public static func ellipse(center: FinitePoint2D, radiusColumn: Double, radiusRow: Double) throws -> Self {
        guard radiusColumn.isFinite, radiusRow.isFinite, radiusColumn > 0, radiusRow > 0 else {
            throw ScalarPlaneStatisticsError.invalidRegion
        }
        let area = Double.pi * radiusColumn * radiusRow
        guard area.isFinite, area > 0 else { throw ScalarPlaneStatisticsError.nonFiniteGeometry }
        let minimum = try FinitePoint2D(x: center.x - radiusColumn, y: center.y - radiusRow)
        let maximum = try FinitePoint2D(x: center.x + radiusColumn, y: center.y + radiusRow)
        guard minimum.x < maximum.x, minimum.y < maximum.y else {
            throw ScalarPlaneStatisticsError.nonFiniteGeometry
        }
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.planar-sample-region.v1"))
        encoder.append(UInt8(0))
        for value in [center.x, center.y, radiusColumn, radiusRow] { try encoder.append(value) }
        return .init(shape: .ellipse(center, radiusColumn, radiusRow), minimum: minimum, maximum: maximum,
            areaInGridUnits: area, boundaryTestCost: 1, contentIdentity: encoder.finalize())
    }

    public static func polygon(_ polygon: SimplePolygon2D) throws -> Self {
        let anchor = polygon.vertices[0]
        var twiceArea = 0.0
        var minX = anchor.x, maxX = anchor.x, minY = anchor.y, maxY = anchor.y
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.planar-sample-region.v1"))
        encoder.append(UInt8(1))
        encoder.append(UInt64(polygon.vertices.count))
        try encoder.append(polygon.boundaryTolerance)
        for (index, point) in polygon.vertices.enumerated() {
            let next = polygon.vertices[(index + 1) % polygon.vertices.count]
            twiceArea += (point.x - anchor.x) * (next.y - anchor.y) - (point.y - anchor.y) * (next.x - anchor.x)
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
            try encoder.append(point.x); try encoder.append(point.y)
        }
        let area = abs(twiceArea) / 2
        guard area.isFinite, area > 0 else { throw ScalarPlaneStatisticsError.nonFiniteGeometry }
        return try .init(shape: .polygon(polygon), minimum: .init(x: minX, y: minY),
            maximum: .init(x: maxX, y: maxY), areaInGridUnits: area,
            boundaryTestCost: polygon.vertices.count, contentIdentity: encoder.finalize())
    }

    /// Exact selected-pixel area, distinct from a fitted contour or hull.
    public static func mask(_ mask: PlanarBinaryMask) throws -> Self {
        try .init(shape: .mask(mask), minimum: .init(x: -0.5, y: -0.5),
            maximum: .init(x: Double(mask.columns) - 0.5, y: Double(mask.rows) - 0.5),
            areaInGridUnits: Double(mask.selectedPixelCount), boundaryTestCost: 1,
            contentIdentity: mask.contentIdentity)
    }

    public func contains(_ point: FinitePoint2D) throws -> Bool {
        // The bounds also prevent subtraction/division overflow for distant points.
        guard point.x >= minimum.x, point.x <= maximum.x,
              point.y >= minimum.y, point.y <= maximum.y else { return false }
        switch shape {
        case .polygon(let polygon): return try polygon.contains(point)
        case .mask(let mask): return try mask.contains(point)
        case .ellipse(let center, let xRadius, let yRadius):
            let x = (point.x - center.x) / xRadius, y = (point.y - center.y) / yRadius
            guard x.isFinite, y.isFinite else { throw ScalarPlaneStatisticsError.nonFiniteGeometry }
            return x * x + y * y <= 1
        }
    }
}

extension PlanarSampleRegion {
    /// Reuse this region's validated primitive for vector display and picking.
    /// Masks retain their separate bounded occupied-run representation.
    public func projected(in viewport: ScalarPlaneContinuousViewport,
                          maximumPointCount: Int) throws -> PlanarRegionProjection {
        try Task.checkCancellation()
        switch shape {
        case .ellipse(let centre, let column, let row):
            guard maximumPointCount >= 4 else { throw PlanarRegionProjectionError.pointLimitExceeded }
            return try .ellipse(center: centre, radiusColumn: column, radiusRow: row, viewport: viewport)
        case .polygon(let polygon):
            guard maximumPointCount >= polygon.vertices.count else {
                throw PlanarRegionProjectionError.pointLimitExceeded
            }
            var points: [FinitePoint2D] = []
            points.reserveCapacity(polygon.vertices.count)
            for point in polygon.vertices {
                try Task.checkCancellation()
                points.append(try viewport.viewportPosition(for: point))
            }
            return .polygon(points)
        case .mask:
            throw PlanarRegionProjectionError.maskRequiresMembership
        }
    }
}
