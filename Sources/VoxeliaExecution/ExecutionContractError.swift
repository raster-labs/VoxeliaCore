// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaExecution supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaExecution requires Apple Silicon ARM64.")
#endif

public enum ExecutionContractError: Error, Equatable, Sendable {
    case invalidGeneration(UInt64)
    case generationOverflow
    case sessionClosed
    case foreignSessionTicket
    case ticketWorkloadIdentityMismatch
    case completionPermitMismatch
    case outputAlreadyAuthorized
}
