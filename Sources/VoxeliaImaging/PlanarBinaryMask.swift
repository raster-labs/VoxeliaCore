// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial
import VoxeliaStorage

public struct PlanarMaskRun: Hashable, Sendable {
    public let row: Int
    public let firstColumn: Int
    public let columnCount: Int
}

/// Packed membership on an index plane. The private unit lattice is solely a
/// storage/rasterization adapter; it asserts no patient or volume geometry.
public struct PlanarBinaryMask: Hashable, Sendable {
    private let mask: BinaryVoxelMask
    public var columns: Int { mask.geometry.dimensions.x }
    public var rows: Int { mask.geometry.dimensions.y }
    public var packedBits: ImmutableByteStorage { mask.storage }
    public var selectedPixelCount: Int { mask.selectedVoxelCount }
    public var contentIdentity: VoxeliaDigest { mask.contentIdentity }

    public init(columns: Int, rows: Int, packedBits: ImmutableByteStorage) throws {
        let geometry = try Self.lattice(columns: columns, rows: rows)
        var identity = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.planar-mask.v1"))
        identity.append(UInt64(columns)); identity.append(UInt64(rows))
        identity.append(packedBits.contentDigest)
        mask = try .init(packedBits: packedBits, geometry: geometry,
            sourceIdentity: .init(domain: .init("voxelia.imaging.planar-mask-input.v1"),
                canonicalPayload: identity.finalize().bytes))
    }

    private init(mask: BinaryVoxelMask) { self.mask = mask }

    public static func empty(columns: Int, rows: Int, budget: ByteStorageBudget) throws -> Self {
        try Task.checkCancellation()
        let dimensions = try VolumeDimensions(x: columns, y: rows, z: 1)
        let count = BinaryVoxelMask.packedByteCount(for: dimensions)
        guard count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: count, maximum: budget.maximumBytes)
        }
        return try .init(columns: columns, rows: rows,
            packedBits: .init(adopting: [UInt8](repeating: 0, count: count), budget: budget))
    }

    /// Radius is explicitly in index-plane units. Capsules are clipped by the
    /// finite lattice; membership editing preserves every untouched bit.
    public func applyingStroke(points: [FinitePoint2D], radius: Double, included: Bool,
                               maximumPointCount: Int, maximumTests: Int, maximumEdits: Int,
                               maximumScratchBytes: Int, budget: ByteStorageBudget) throws -> Self {
        try Task.checkCancellation()
        guard maximumEdits >= 0, maximumScratchBytes >= 0 else {
            throw PlanarVoxelBrushError.invalidParameters
        }
        let (scratch, overflow) = maximumEdits.multipliedReportingOverflow(by: MemoryLayout<VoxelMembershipEdit>.stride)
        guard !overflow, scratch <= maximumScratchBytes else { throw PlanarVoxelBrushError.outputLimitExceeded }
        let stroke = try PlanarVoxelBrushStroke(frame: mask.geometry.frame, points: points, radius: radius,
            halfDepth: 0, maximumPointCount: maximumPointCount)
        let edits = try stroke.assignments(in: mask.geometry, included: included,
            maximumTests: maximumTests, maximumEdits: maximumEdits)
        let result = try mask.applying(edits, maximumEdits: maximumEdits, budget: budget)
        try Task.checkCancellation()
        return .init(mask: result)
    }

    public func contains(column: Int, row: Int) throws -> Bool { try mask.contains(x: column, y: row, z: 0) }

    /// Pixel cells are half-open, centred at integral source coordinates.
    public func contains(_ point: FinitePoint2D) throws -> Bool {
        guard point.x >= -0.5, point.y >= -0.5,
              point.x < Double(columns) - 0.5, point.y < Double(rows) - 0.5 else { return false }
        return try contains(column: Int((point.x + 0.5).rounded(.down)), row: Int((point.y + 0.5).rounded(.down)))
    }

    /// Horizontal runs for bounded vector presentation; no contour conversion.
    public func runs(maximumRunCount: Int, maximumPixelCount: Int) throws -> [PlanarMaskRun] {
        try Task.checkCancellation()
        guard maximumRunCount >= 0, maximumPixelCount >= 0 else { throw PlanarVoxelBrushError.invalidParameters }
        guard mask.geometry.dimensions.voxelCount <= maximumPixelCount else {
            throw PlanarVoxelBrushError.workLimitExceeded
        }
        var result: [PlanarMaskRun] = []
        for row in 0..<rows {
            try Task.checkCancellation()
            var first: Int?
            for column in 0...columns {
                if column.isMultiple(of: 4096) { try Task.checkCancellation() }
                let included = column < columns ? try contains(column: column, row: row) : false
                if included { if first == nil { first = column } } else if let start = first {
                    guard result.count < maximumRunCount else { throw PlanarVoxelBrushError.outputLimitExceeded }
                    result.append(.init(row: row, firstColumn: start, columnCount: column - start))
                    first = nil
                }
            }
        }
        return result
    }

    private static func lattice(columns: Int, rows: Int) throws -> VoxelCenterGeometry {
        try .init(dimensions: .init(x: columns, y: rows, z: 1), origin: .init(x: 0, y: 0, z: 0),
            xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1))
    }
}
