// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// Exact quarter rotations in a coordinate system with x increasing rightward
/// and y increasing downward. No trigonometric approximation is involved.
public enum ScalarPlaneQuarterTurn: UInt8, CaseIterable, Hashable, Sendable {
    case zero
    case clockwise90
    case clockwise180
    case clockwise270

    fileprivate var inverse: Self {
        switch self {
        case .zero: .zero
        case .clockwise90: .clockwise270
        case .clockwise180: .clockwise180
        case .clockwise270: .clockwise90
        }
    }

    fileprivate func applying(to position: FinitePoint2D) throws -> FinitePoint2D {
        switch self {
        case .zero: position
        case .clockwise90: try .init(x: -position.y, y: position.x)
        case .clockwise180: try .init(x: -position.x, y: -position.y)
        case .clockwise270: try .init(x: position.y, y: -position.x)
        }
    }
}

/// One immutable mapping for both plane sampling and coordinate conversion.
/// Reference and output pixel centres use integer coordinates: their respective
/// outer edges are -0.5 and extent - 0.5. Fit uses the reference grid's physical
/// pixel footprint, preserving anisotropic spacing. Fit precedes reflection,
/// rotation, magnification and translation; rotation does not refit the field.
/// Translation is in output pixels. All transforms act about the grid centres.
///
/// By default the output grid has isotropic spacing in reference coordinates.
/// An explicit display pixel aspect instead controls screen proportions while
/// the output grid stays in the original sampling coordinates. This changes
/// neither source spacing nor the units or meaning of the source geometry.
/// Coordinates outside either rectangle remain meaningful extrapolations;
/// clipping and source support are separate from this invertible geometry.
/// The reference depth axis is preserved even when a reflection changes frame
/// handedness. This contract owns no samples, surface, rendering or execution.
public struct ScalarPlaneViewport: Hashable, Sendable {
    public let grid: ScalarSamplingGrid
    public let contentIdentity: VoxeliaDigest
    /// Explicit displayed pixel height / width. Nil preserves reference spacing.
    /// The ratio is dimensionless and grants no physical measurement authority.
    public let displayPixelAspectRatio: Double?
    private let mapping: ScalarPlaneViewportMapping

    public var referenceGrid: ScalarSamplingGrid { mapping.reference }

    public init(
        referenceGrid: ScalarSamplingGrid, columns: Int, rows: Int,
        magnification: Double = 1, translation: FinitePoint2D = .zero,
        quarterTurn: ScalarPlaneQuarterTurn = .zero,
        reflectColumns: Bool = false, reflectRows: Bool = false,
        displayPixelAspectRatio: Double? = nil
    ) throws {
        let mapping = try ScalarPlaneViewportMapping(
            reference: referenceGrid, columns: columns, rows: rows,
            magnification: magnification, translation: translation,
            quarterTurn: quarterTurn, reflectColumns: reflectColumns, reflectRows: reflectRows,
            displayPixelAspectRatio: displayPixelAspectRatio)
        let grid = try mapping.makeGrid()
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.plane-viewport.v1"))
        encoder.append(referenceGrid.contentIdentity)
        encoder.append(grid.contentIdentity)
        try encoder.append(magnification)
        try encoder.append(translation.x)
        try encoder.append(translation.y)
        encoder.append(quarterTurn.rawValue)
        encoder.append(UInt8(reflectColumns ? 1 : 0))
        encoder.append(UInt8(reflectRows ? 1 : 0))
        if let displayPixelAspectRatio {
            encoder.append("display-pixel-aspect")
            try encoder.append(displayPixelAspectRatio)
        }
        self.displayPixelAspectRatio = displayPixelAspectRatio
        self.grid = grid
        self.mapping = mapping
        contentIdentity = encoder.finalize()
    }

    public func referencePosition(at viewportPosition: FinitePoint2D) throws -> FinitePoint2D {
        try mapping.referencePosition(at: viewportPosition)
    }

    public func viewportPosition(for referencePosition: FinitePoint2D) throws -> FinitePoint2D {
        try mapping.viewportPosition(for: referencePosition)
    }
}

private struct ScalarPlaneViewportMapping: Hashable, Sendable {
    let reference: ScalarSamplingGrid
    let columns: Int
    let rows: Int
    let translation: FinitePoint2D
    let quarterTurn: ScalarPlaneQuarterTurn
    let columnSign: Double
    let rowSign: Double
    let pixelsPerUnit: Double
    let displayColumnSpacing: Double
    let displayRowSpacing: Double
    let referenceCenter: FinitePoint2D
    let viewportCenter: FinitePoint2D

    init(
        reference: ScalarSamplingGrid, columns: Int, rows: Int,
        magnification: Double, translation: FinitePoint2D,
        quarterTurn: ScalarPlaneQuarterTurn, reflectColumns: Bool, reflectRows: Bool,
        displayPixelAspectRatio: Double?
    ) throws {
        guard columns > 0, rows > 0, magnification.isFinite, magnification > 0,
              let width = Double(exactly: columns), let height = Double(exactly: rows),
              let referenceWidth = Double(exactly: reference.columns),
              let referenceHeight = Double(exactly: reference.rows) else {
            throw ImagingContractError.invalidSamplingGrid
        }
        if let displayPixelAspectRatio {
            guard displayPixelAspectRatio.isFinite, displayPixelAspectRatio > 0,
                  (1 / displayPixelAspectRatio).isFinite else {
                throw ImagingContractError.invalidSamplingGrid
            }
        }
        let displayColumnSpacing = displayPixelAspectRatio == nil ? reference.columnSpacing : 1
        let displayRowSpacing = displayPixelAspectRatio ?? reference.rowSpacing
        let physicalWidth = referenceWidth * displayColumnSpacing
        let physicalHeight = referenceHeight * displayRowSpacing
        let fit = min(width / physicalWidth, height / physicalHeight)
        let pixelsPerUnit = fit * magnification
        guard physicalWidth.isFinite, physicalHeight.isFinite,
              physicalWidth > 0, physicalHeight > 0,
              pixelsPerUnit.isFinite, pixelsPerUnit > 0,
              (1 / pixelsPerUnit).isFinite, 1 / pixelsPerUnit > 0 else {
            throw ImagingContractError.invalidSamplingGrid
        }
        self.reference = reference
        self.columns = columns
        self.rows = rows
        self.translation = translation
        self.quarterTurn = quarterTurn
        columnSign = reflectColumns ? -1 : 1
        rowSign = reflectRows ? -1 : 1
        self.pixelsPerUnit = pixelsPerUnit
        self.displayColumnSpacing = displayColumnSpacing
        self.displayRowSpacing = displayRowSpacing
        referenceCenter = try .init(x: (referenceWidth - 1) / 2, y: (referenceHeight - 1) / 2)
        viewportCenter = try .init(x: (width - 1) / 2, y: (height - 1) / 2)
    }

    func viewportPosition(for position: FinitePoint2D) throws -> FinitePoint2D {
        let physical = try FinitePoint2D(
            x: (position.x - referenceCenter.x) * displayColumnSpacing * columnSign,
            y: (position.y - referenceCenter.y) * displayRowSpacing * rowSign)
        let rotated = try quarterTurn.applying(to: physical)
        return try FinitePoint2D(
            x: rotated.x * pixelsPerUnit + viewportCenter.x + translation.x,
            y: rotated.y * pixelsPerUnit + viewportCenter.y + translation.y)
    }

    func referencePosition(at position: FinitePoint2D) throws -> FinitePoint2D {
        let physical = try FinitePoint2D(
            x: (position.x - viewportCenter.x - translation.x) / pixelsPerUnit,
            y: (position.y - viewportCenter.y - translation.y) / pixelsPerUnit)
        let rotated = try quarterTurn.inverse.applying(to: physical)
        return try FinitePoint2D(
            x: rotated.x * columnSign / displayColumnSpacing + referenceCenter.x,
            y: rotated.y * rowSign / displayRowSpacing + referenceCenter.y)
    }

    func makeGrid() throws -> ScalarSamplingGrid {
        let first = try referencePosition(at: .zero)
        let origin = try reference.frame.origin
            .adding(reference.frame.xAxis.vector.scaled(by: first.x * reference.columnSpacing))
            .adding(reference.frame.yAxis.vector.scaled(by: first.y * reference.rowSpacing))
        let right = try quarterTurn.inverse.applying(to: FinitePoint2D(x: 1, y: 0))
        let down = try quarterTurn.inverse.applying(to: FinitePoint2D(x: 0, y: 1))
        let frame = try CartesianFrame3D(origin: origin,
            xAxis: axis(x: right.x * columnSign, y: right.y * rowSign),
            yAxis: axis(x: down.x * columnSign, y: down.y * rowSign),
            zAxis: reference.frame.zAxis)
        return try ScalarSamplingGrid(frame: frame, columns: columns, rows: rows,
            columnSpacing: (1 / pixelsPerUnit) * sourceScale(along: right),
            rowSpacing: (1 / pixelsPerUnit) * sourceScale(along: down))
    }

    private func sourceScale(along axis: FinitePoint2D) -> Double {
        axis.x == 0 ? reference.rowSpacing / displayRowSpacing
            : reference.columnSpacing / displayColumnSpacing
    }

    private func axis(x: Double, y: Double) throws -> UnitVector3D {
        let first = reference.frame.xAxis
        let second = reference.frame.yAxis
        return try UnitVector3D(x: first.x * x + second.x * y,
            y: first.y * x + second.y * y, z: first.z * x + second.z * y)
    }
}
