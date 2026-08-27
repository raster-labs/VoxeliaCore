// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

public enum StorageRefusalRegistry {
  public static let all: [VoxeliaRefusalIdentity] = [
    VoxeliaRefusalIdentity(
      code: "VOX-STO-001", severity: .operational,
      typeName: "StorageContractError", caseName: "invalidBudget"),
    VoxeliaRefusalIdentity(
      code: "VOX-STO-002", severity: .operational,
      typeName: "StorageContractError", caseName: "budgetExceeded"),
    VoxeliaRefusalIdentity(
      code: "VOX-STO-003", severity: .operational,
      typeName: "StorageContractError", caseName: "indexOutOfBounds"),
    row("004", .safety, "invalidResourceBudget"),
    row("005", .safety, "invalidResourceFootprint"),
    row("006", .safety, "resourceFootprintOverflow"),
    row("007", .operational, "resourceBudgetExceeded"),
    row("008", .operational, "resourceReservationAlreadyActive"),
    row("009", .safety, "resourceLedgerIdentityMismatch"),
    row("010", .safety, "resourcePermitMismatch"),
    row("011", .operational, "resourceReservationNotActive"),
    row("012", .safety, "resourceAccountingOverflow"),
  ]

  public static func identity(for error: StorageContractError) -> VoxeliaRefusalIdentity {
    switch error {
    case .invalidBudget: all[0]
    case .budgetExceeded: all[1]
    case .indexOutOfBounds: all[2]
    case .invalidResourceBudget: all[3]
    case .invalidResourceFootprint: all[4]
    case .resourceFootprintOverflow: all[5]
    case .resourceBudgetExceeded: all[6]
    case .resourceReservationAlreadyActive: all[7]
    case .resourceLedgerIdentityMismatch: all[8]
    case .resourcePermitMismatch: all[9]
    case .resourceReservationNotActive: all[10]
    case .resourceAccountingOverflow: all[11]
    }
  }

  private static func row(
    _ suffix: String,
    _ severity: VoxeliaRefusalSeverity,
    _ caseName: String
  ) -> VoxeliaRefusalIdentity {
    VoxeliaRefusalIdentity(
      code: "VOX-STO-\(suffix)", severity: severity,
      typeName: "StorageContractError", caseName: caseName
    )
  }
}
