// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// A virtual stack framing the complete voxel support in x/y and spanning all
/// projected sample centres in z. Each plane is constructed on demand; no image,
/// sample array or list of planes is allocated. The caller supplies the frame,
/// maximum spacing in its world units, and independent count limits. No count
/// is silently capped and no requested maximum spacing is silently increased.
public struct ScalarVolumePlaneStack: Hashable, Sendable {
    public let projection: VoxelGridProjection
    public let firstGrid: ScalarSamplingGrid
    public let depth: ScalarSamplingDepth
    public let contentIdentity: VoxeliaDigest

    public var planeCount: Int { depth.sampleCount }
    public var planeSpacing: Double {
        planeCount == 1 ? 0 : (depth.lastOffset - depth.firstOffset) / Double(planeCount - 1)
    }

    public init(geometry: VoxelCenterGeometry, frame: CartesianFrame3D,
                maximumSpacing: VoxelSpacing3D, maximumCounts: VolumeDimensions) throws {
        let projection = try VoxelGridProjection(geometry: geometry, onto: frame)
        let support = projection.voxelSupport
        let columns = try Self.count(span: support.extent.x, maximumSpacing: maximumSpacing.x,
            maximumCount: maximumCounts.x, includingEndpoints: false)
        let rows = try Self.count(span: support.extent.y, maximumSpacing: maximumSpacing.y,
            maximumCount: maximumCounts.y, includingEndpoints: false)
        let planes = try Self.count(span: projection.sampleCenters.extent.z, maximumSpacing: maximumSpacing.z,
            maximumCount: maximumCounts.z, includingEndpoints: true)
        let columnSpacing = support.extent.x / Double(columns)
        let rowSpacing = support.extent.y / Double(rows)
        let firstCenter = try projection.projectedToWorld.transform(FinitePoint3D(
            x: support.minimum.x + columnSpacing / 2, y: support.minimum.y + rowSpacing / 2,
            z: projection.sampleCenters.minimum.z))
        firstGrid = try ScalarSamplingGrid(frame: CartesianFrame3D(origin: firstCenter,
            xAxis: frame.xAxis, yAxis: frame.yAxis, zAxis: frame.zAxis),
            columns: columns, rows: rows, columnSpacing: columnSpacing, rowSpacing: rowSpacing)
        depth = try ScalarSamplingDepth(firstOffset: 0, lastOffset: projection.sampleCenters.extent.z,
            sampleCount: planes)
        self.projection = projection
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.volume-plane-stack.v1"))
        encoder.append(projection.contentIdentity)
        encoder.append(firstGrid.contentIdentity)
        encoder.append(depth.contentIdentity)
        for value in [maximumSpacing.x, maximumSpacing.y, maximumSpacing.z] { try encoder.append(value) }
        for value in [maximumCounts.x, maximumCounts.y, maximumCounts.z] { encoder.append(UInt64(value)) }
        contentIdentity = encoder.finalize()
        // Construction validates the far plane too, without materializing a stack.
        _ = try grid(at: planeCount - 1)
    }

    public func grid(at index: Int) throws -> ScalarSamplingGrid {
        let offset = try depth.offset(at: index)
        let origin = try firstGrid.point(column: 0, row: 0, depthOffset: offset)
        return try ScalarSamplingGrid(frame: CartesianFrame3D(origin: origin,
            xAxis: firstGrid.frame.xAxis, yAxis: firstGrid.frame.yAxis, zAxis: firstGrid.frame.zAxis),
            columns: firstGrid.columns, rows: firstGrid.rows,
            columnSpacing: firstGrid.columnSpacing, rowSpacing: firstGrid.rowSpacing)
    }

    private static func count(span: Double, maximumSpacing: Double, maximumCount: Int,
                              includingEndpoints: Bool) throws -> Int {
        if span == 0, includingEndpoints { return 1 }
        let requested = max(1, (span / maximumSpacing).rounded(.up))
        guard var intervals = Int(exactly: requested), intervals > 0 else {
            throw ImagingContractError.samplingWorkOverflow
        }
        // A quotient at an integer boundary may round down. Refine by one
        // interval if needed so the admitted maximum spacing remains true.
        if span / Double(intervals) > maximumSpacing {
            let (next, overflow) = intervals.addingReportingOverflow(1)
            guard !overflow else { throw ImagingContractError.samplingWorkOverflow }
            intervals = next
        }
        let (count, overflow) = intervals.addingReportingOverflow(includingEndpoints ? 1 : 0)
        guard !overflow, let exact = Double(exactly: count), exact - (exact - 0.5) == 0.5 else {
            throw ImagingContractError.samplingWorkOverflow
        }
        guard count <= maximumCount else {
            throw ImagingContractError.samplingBudgetExceeded(field: .sampleCount,
                required: count, maximum: maximumCount)
        }
        return count
    }
}
