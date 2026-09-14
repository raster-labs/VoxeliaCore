// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// A rectangular lattice of sample centres in an explicitly supplied frame.
/// Frame x/y follow increasing column/row; z is the depth-sampling direction.
/// The origin is the first centre, with no hidden half-pixel translation.
public struct ScalarSamplingGrid: Hashable, Sendable {
    public let frame: CartesianFrame3D
    public let columns: Int
    public let rows: Int
    public let columnSpacing: Double
    public let rowSpacing: Double
    public let pixelCount: Int
    public let contentIdentity: VoxeliaDigest

    public init(frame: CartesianFrame3D, columns: Int, rows: Int,
                columnSpacing: Double, rowSpacing: Double) throws {
        guard columns > 0, rows > 0, columnSpacing.isFinite, rowSpacing.isFinite,
              columnSpacing > 0, rowSpacing > 0 else {
            throw ImagingContractError.invalidSamplingGrid
        }
        let (count, overflow) = columns.multipliedReportingOverflow(by: rows)
        guard !overflow else { throw ImagingContractError.samplingWorkOverflow }
        self.frame = frame
        self.columns = columns
        self.rows = rows
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        pixelCount = count
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.sampling-grid.v1"))
        for value in [frame.origin.x, frame.origin.y, frame.origin.z,
                      frame.xAxis.x, frame.xAxis.y, frame.xAxis.z,
                      frame.yAxis.x, frame.yAxis.y, frame.yAxis.z,
                      frame.zAxis.x, frame.zAxis.y, frame.zAxis.z, columnSpacing, rowSpacing] {
            try encoder.append(value)
        }
        encoder.append(UInt64(columns))
        encoder.append(UInt64(rows))
        contentIdentity = encoder.finalize()
        for column in [0, columns - 1] {
            for row in [0, rows - 1] { _ = try point(column: column, row: row, depthOffset: 0) }
        }
    }

    public func point(column: Int, row: Int, depthOffset: Double = 0) throws -> FinitePoint3D {
        guard (0..<columns).contains(column) else {
            throw ImagingContractError.indexOutOfBounds(axis: .x, index: column, upperBound: columns)
        }
        guard (0..<rows).contains(row) else {
            throw ImagingContractError.indexOutOfBounds(axis: .y, index: row, upperBound: rows)
        }
        do {
            return try frame.origin
                .adding(frame.xAxis.vector.scaled(by: Double(column) * columnSpacing))
                .adding(frame.yAxis.vector.scaled(by: Double(row) * rowSpacing))
                .adding(frame.zAxis.vector.scaled(by: depthOffset))
        } catch {
            throw ImagingContractError.invalidSamplingGrid
        }
    }
}

/// Uniformly spaced, endpoint-inclusive point samples along a grid's z axis.
/// A single sample requires equal endpoints. Thickness, count and reduction
/// selection belong to the creating layer, not an implicit rendering default.
public struct ScalarSamplingDepth: Hashable, Sendable {
    public let firstOffset: Double
    public let lastOffset: Double
    public let sampleCount: Int
    public let contentIdentity: VoxeliaDigest

    public init(firstOffset: Double, lastOffset: Double, sampleCount: Int) throws {
        guard firstOffset.isFinite, lastOffset.isFinite, sampleCount > 0,
              (sampleCount == 1 ? firstOffset == lastOffset : firstOffset < lastOffset),
              (lastOffset - firstOffset).isFinite else {
            throw ImagingContractError.invalidSamplingDepth
        }
        self.firstOffset = firstOffset == 0 ? 0 : firstOffset
        self.lastOffset = lastOffset == 0 ? 0 : lastOffset
        self.sampleCount = sampleCount
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.sampling-depth.v1"))
        try encoder.append(self.firstOffset)
        try encoder.append(self.lastOffset)
        encoder.append(UInt64(sampleCount))
        contentIdentity = encoder.finalize()
    }

    public func offset(at index: Int) throws -> Double {
        guard (0..<sampleCount).contains(index) else {
            throw ImagingContractError.indexOutOfBounds(axis: .z, index: index, upperBound: sampleCount)
        }
        if index == 0 { return firstOffset }
        if index == sampleCount - 1 { return lastOffset }
        return firstOffset + (lastOffset - firstOffset) * (Double(index) / Double(sampleCount - 1))
    }
}

public enum ScalarSampleReduction: UInt8, Hashable, Sendable {
    case maximum = 0
    case minimum = 1
    /// Mean weighted by included interpolation coverage. Outside support and
    /// excluded samples contribute no scalar and zero coverage.
    case mean = 2
}

public enum ScalarSamplingBudgetField: String, Hashable, Sendable {
    case outputBytes
    case sampleCount
}

/// Payload and work ceilings for one explicit numerical operation. Byte count
/// covers the result array elements, not allocator bookkeeping or source storage.
public struct ScalarGridSamplingBudget: Hashable, Sendable {
    public let maximumOutputBytes: Int
    public let maximumSampleCount: Int

    public init(maximumOutputBytes: Int, maximumSampleCount: Int) throws {
        guard maximumOutputBytes >= 0, maximumSampleCount >= 0 else {
            throw ImagingContractError.invalidSamplingBudget
        }
        self.maximumOutputBytes = maximumOutputBytes
        self.maximumSampleCount = maximumSampleCount
    }
}
