// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaExecution supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaExecution requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ExecutionSuppressionReason: String, Hashable, Sendable {
    case superseded
    case explicitlyCancelled
    case sessionClosed
}

public enum ExecutionAdmissionDecision: Hashable, Sendable {
    case admitted
    case suppressed(ExecutionSuppressionReason)
}

public enum ExecutionCompletionDecision: Hashable, Sendable {
    case completed(ExecutionCompletionPermit)
    case suppressed(ExecutionSuppressionReason)
}

public enum ExecutionOutputDecision: Hashable, Sendable {
    case authorized
    case suppressed(ExecutionSuppressionReason)
}

public struct ExecutionCancellation: Hashable, Sendable {
    public let ticket: ExecutionTicket
    public let reason: ExecutionSuppressionReason
}

public struct LatestWinsExecutionSnapshot: Hashable, Sendable {
    public let sessionIdentity: ExecutionSessionIdentity
    public let currentTicket: ExecutionTicket?
    public let currentCancellation: ExecutionCancellation?
    public let isClosed: Bool
    public let completedGeneration: ExecutionGeneration?
    public let outputAuthorized: Bool
}

public actor LatestWinsExecutionGate {
    public nonisolated let sessionIdentity: ExecutionSessionIdentity

    private var currentTicket: ExecutionTicket?
    private var currentCancellation: ExecutionCancellation?
    private var isClosed = false
    private var completionPermit: ExecutionCompletionPermit?
    private var outputAuthorized = false

    public init(sessionIdentity: ExecutionSessionIdentity) {
        self.sessionIdentity = sessionIdentity
    }

    public func submit(workloadIdentity: VoxeliaDigest) throws -> ExecutionTicket {
        guard !isClosed else { throw ExecutionContractError.sessionClosed }
        let generation: ExecutionGeneration
        if let currentTicket {
            generation = try currentTicket.generation.advanced()
        } else {
            generation = try ExecutionGeneration(1)
        }
        let ticket = try ExecutionTicket(
            sessionIdentity: sessionIdentity,
            generation: generation,
            workloadIdentity: workloadIdentity
        )
        currentTicket = ticket
        currentCancellation = nil
        completionPermit = nil
        outputAuthorized = false
        return ticket
    }

    @discardableResult
    public func cancelCurrent() -> ExecutionCancellation? {
        guard !isClosed, let currentTicket else { return nil }
        if let currentCancellation { return currentCancellation }
        let cancellation = ExecutionCancellation(
            ticket: currentTicket,
            reason: .explicitlyCancelled
        )
        currentCancellation = cancellation
        return cancellation
    }

    @discardableResult
    public func close() -> ExecutionCancellation? {
        guard !isClosed else { return currentCancellation }
        isClosed = true
        guard let currentTicket else { return nil }
        let cancellation = ExecutionCancellation(ticket: currentTicket, reason: .sessionClosed)
        currentCancellation = cancellation
        return cancellation
    }

    public func admissionDecision(for ticket: ExecutionTicket) throws -> ExecutionAdmissionDecision {
        try validateSession(ticket)
        if isClosed { return .suppressed(.sessionClosed) }
        guard ticket == currentTicket else { return .suppressed(.superseded) }
        if let currentCancellation { return .suppressed(currentCancellation.reason) }
        return .admitted
    }

    public func completionDecision(for ticket: ExecutionTicket) throws -> ExecutionCompletionDecision {
        switch try admissionDecision(for: ticket) {
        case .suppressed(let reason):
            return .suppressed(reason)
        case .admitted:
            if let completionPermit { return .completed(completionPermit) }
            let permit = try ExecutionCompletionPermit(ticket: ticket)
            completionPermit = permit
            return .completed(permit)
        }
    }

    public func outputDecision(for permit: ExecutionCompletionPermit) throws -> ExecutionOutputDecision {
        try validateSession(permit.ticket)
        if isClosed { return .suppressed(.sessionClosed) }
        guard permit.ticket == currentTicket else { return .suppressed(.superseded) }
        if let currentCancellation { return .suppressed(currentCancellation.reason) }
        guard permit == completionPermit else {
            throw ExecutionContractError.completionPermitMismatch
        }
        guard !outputAuthorized else {
            throw ExecutionContractError.outputAlreadyAuthorized
        }
        outputAuthorized = true
        return .authorized
    }

    public func snapshot() -> LatestWinsExecutionSnapshot {
        LatestWinsExecutionSnapshot(
            sessionIdentity: sessionIdentity,
            currentTicket: currentTicket,
            currentCancellation: currentCancellation,
            isClosed: isClosed,
            completedGeneration: completionPermit?.ticket.generation,
            outputAuthorized: outputAuthorized
        )
    }

    private func validateSession(_ ticket: ExecutionTicket) throws {
        guard ticket.sessionIdentity == sessionIdentity else {
            throw ExecutionContractError.foreignSessionTicket
        }
    }
}
