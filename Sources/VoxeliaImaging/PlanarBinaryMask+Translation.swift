// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaStorage

extension PlanarBinaryMask {
    /// Translates packed membership by integral index cells without resampling.
    /// Rejects any selected cell outside the unchanged lattice; never clips or
    /// wraps membership. Work and output storage are admitted before allocation.
    public func translated(columns columnOffset: Int, rows rowOffset: Int,
                           maximumPixelCount: Int, budget: ByteStorageBudget) throws -> Self {
        try Task.checkCancellation()
        guard maximumPixelCount >= 0 else { throw PlanarVoxelBrushError.invalidParameters }
        let (pixels, overflow) = columns.multipliedReportingOverflow(by: rows)
        guard !overflow, pixels <= maximumPixelCount else { throw PlanarVoxelBrushError.workLimitExceeded }
        guard packedBits.count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(requested: packedBits.count, maximum: budget.maximumBytes)
        }
        if columnOffset == 0 && rowOffset == 0 { return self }
        var result = [UInt8](repeating: 0, count: packedBits.count)
        for row in 0..<rows {
            try Task.checkCancellation()
            for column in 0..<columns {
                if column.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard try contains(column: column, row: row) else { continue }
                let (targetColumn, columnOverflow) = column.addingReportingOverflow(columnOffset)
                let (targetRow, rowOverflow) = row.addingReportingOverflow(rowOffset)
                guard !columnOverflow, !rowOverflow, targetColumn >= 0, targetColumn < columns,
                      targetRow >= 0, targetRow < rows else { throw PlanarVoxelBrushError.invalidParameters }
                // Both dimensions and the total product were admitted above.
                let index = targetRow * columns + targetColumn
                result[index / 8] |= UInt8(1) << (index % 8)
            }
        }
        try Task.checkCancellation()
        return try .init(columns: columns, rows: rows, packedBits: .init(adopting: result, budget: budget))
    }
}
