// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

public enum StorageContractError: Error, Equatable, Sendable {
    case invalidBudget(maximum: Int)
    case budgetExceeded(requested: Int, maximum: Int)
    case indexOutOfBounds(index: Int, upperBound: Int)
    case invalidResourceBudget
    case invalidResourceFootprint
    case resourceFootprintOverflow
    case resourceBudgetExceeded(requested: UInt64, available: UInt64)
    case resourceReservationAlreadyActive
    case resourceLedgerIdentityMismatch
    case resourcePermitMismatch
    case resourceReservationNotActive
    case resourceAccountingOverflow
}
