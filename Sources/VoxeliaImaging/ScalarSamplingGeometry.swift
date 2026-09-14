// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

public enum ScalarSamplingGeometryRefusal: String, Error, Sendable {
    case invalidRowLimit = "VOX-IM-ROWS-001"
    case rowLimitExceeded = "VOX-IM-ROWS-002"
}

/// A bounded raster whose rows each have an independent world-space frame.
/// Each origin is the first sample centre; x advances columns and z advances
/// depth. The y axis completes the frame and does not advance between rows.
/// There is no inferred along-row distance, anatomy, source or interpolation
/// between rows. The creating layer retains any path/station interpretation.
public struct ScalarSamplingRows: Hashable, Sendable {
    public let frames: [CartesianFrame3D]
    public let columns: Int
    public let columnSpacing: Double
    public var rows: Int { frames.count }
    public let pixelCount: Int
    /// Retained frame-array element payload only, excluding allocator overhead.
    public let geometryPayloadBytes: Int
    public let contentIdentity: VoxeliaDigest

    public init(frames: [CartesianFrame3D], columns: Int, columnSpacing: Double,
                maximumRowCount: Int) throws {
        try Task.checkCancellation()
        guard maximumRowCount > 0 else { throw ScalarSamplingGeometryRefusal.invalidRowLimit }
        guard frames.count <= maximumRowCount else { throw ScalarSamplingGeometryRefusal.rowLimitExceeded }
        guard !frames.isEmpty, columns > 0, columnSpacing.isFinite, columnSpacing > 0 else {
            throw ImagingContractError.invalidSamplingGrid
        }
        let (pixels, pixelOverflow) = columns.multipliedReportingOverflow(by: frames.count)
        let (bytes, byteOverflow) = frames.count.multipliedReportingOverflow(by: MemoryLayout<CartesianFrame3D>.stride)
        guard !pixelOverflow, !byteOverflow else { throw ImagingContractError.samplingWorkOverflow }
        self.frames = frames
        self.columns = columns
        self.columnSpacing = columnSpacing
        pixelCount = pixels
        geometryPayloadBytes = bytes
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.sampling-rows.v1"))
        encoder.append(UInt64(columns))
        encoder.append(UInt64(frames.count))
        try encoder.append(columnSpacing)
        for (index, frame) in frames.enumerated() {
            if index & 127 == 0 { try Task.checkCancellation() }
            for value in [frame.origin.x, frame.origin.y, frame.origin.z,
                          frame.xAxis.x, frame.xAxis.y, frame.xAxis.z,
                          frame.yAxis.x, frame.yAxis.y, frame.yAxis.z,
                          frame.zAxis.x, frame.zAxis.y, frame.zAxis.z] {
                try encoder.append(value)
            }
            _ = try Self.point(frame: frame, column: columns - 1, spacing: columnSpacing, depthOffset: 0)
        }
        try Task.checkCancellation()
        contentIdentity = encoder.finalize()
    }

    public func point(column: Int, row: Int, depthOffset: Double = 0) throws -> FinitePoint3D {
        guard (0..<columns).contains(column) else {
            throw ImagingContractError.indexOutOfBounds(axis: .x, index: column, upperBound: columns)
        }
        guard frames.indices.contains(row) else {
            throw ImagingContractError.indexOutOfBounds(axis: .y, index: row, upperBound: rows)
        }
        return try Self.point(frame: frames[row], column: column, spacing: columnSpacing, depthOffset: depthOffset)
    }

    private static func point(frame: CartesianFrame3D, column: Int, spacing: Double,
                              depthOffset: Double) throws -> FinitePoint3D {
        do {
            return try frame.origin.adding(frame.xAxis.vector.scaled(by: Double(column) * spacing))
                .adding(frame.zAxis.vector.scaled(by: depthOffset))
        } catch { throw ImagingContractError.invalidSamplingGrid }
    }
}

/// The world sampling map of one raster. A row layout is never represented as
/// a planar grid, and consumers must explicitly handle or refuse that layout.
public enum ScalarSamplingGeometry: Hashable, Sendable {
    case plane(ScalarSamplingGrid)
    case rows(ScalarSamplingRows)

    public var columns: Int {
        switch self { case .plane(let grid): grid.columns; case .rows(let grid): grid.columns }
    }
    public var rows: Int {
        switch self { case .plane(let grid): grid.rows; case .rows(let grid): grid.rows }
    }
    public var pixelCount: Int {
        switch self { case .plane(let grid): grid.pixelCount; case .rows(let grid): grid.pixelCount }
    }
    public var contentIdentity: VoxeliaDigest {
        switch self { case .plane(let grid): grid.contentIdentity; case .rows(let grid): grid.contentIdentity }
    }
    public func point(column: Int, row: Int, depthOffset: Double = 0) throws -> FinitePoint3D {
        switch self {
        case .plane(let grid): try grid.point(column: column, row: row, depthOffset: depthOffset)
        case .rows(let grid): try grid.point(column: column, row: row, depthOffset: depthOffset)
        }
    }

    /// Linear geometry needs only its corners; explicit rows need each row's
    /// two column endpoints at both depth endpoints. No pixel payload is created.
    func validate(depth: ScalarSamplingDepth) throws {
        switch self {
        case .plane:
            for row in [0, rows - 1] { try validate(row: row, depth: depth) }
        case .rows:
            for row in 0..<rows {
                if row & 127 == 0 { try Task.checkCancellation() }
                try validate(row: row, depth: depth)
            }
        }
    }
    private func validate(row: Int, depth: ScalarSamplingDepth) throws {
        for column in [0, columns - 1] {
            for offset in [depth.firstOffset, depth.lastOffset] {
                _ = try point(column: column, row: row, depthOffset: offset)
            }
        }
    }
}
