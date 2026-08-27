// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaExecution supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaExecution requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct ExecutionSessionIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.execution.session.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

public struct ExecutionGeneration: Hashable, Comparable, Sendable {
    public let rawValue: UInt64

    public init(_ rawValue: UInt64) throws {
        guard rawValue > 0 else {
            throw ExecutionContractError.invalidGeneration(rawValue)
        }
        self.rawValue = rawValue
    }

    public func advanced() throws -> ExecutionGeneration {
        let (next, overflow) = rawValue.addingReportingOverflow(1)
        guard !overflow else { throw ExecutionContractError.generationOverflow }
        return try ExecutionGeneration(next)
    }

    public static func < (lhs: ExecutionGeneration, rhs: ExecutionGeneration) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ExecutionTicket: Hashable, Sendable {
    public let sessionIdentity: ExecutionSessionIdentity
    public let generation: ExecutionGeneration
    public let workloadIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest

    init(
        sessionIdentity: ExecutionSessionIdentity,
        generation: ExecutionGeneration,
        workloadIdentity: VoxeliaDigest
    ) throws {
        self.sessionIdentity = sessionIdentity
        self.generation = generation
        self.workloadIdentity = workloadIdentity
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.execution.ticket.v1")
        )
        encoder.append(sessionIdentity.digest)
        encoder.append(generation.rawValue)
        encoder.append(workloadIdentity)
        contentIdentity = encoder.finalize()
    }

    public func validate(workloadIdentity: VoxeliaDigest) throws {
        guard self.workloadIdentity == workloadIdentity else {
            throw ExecutionContractError.ticketWorkloadIdentityMismatch
        }
    }
}

public struct ExecutionCompletionPermit: Hashable, Sendable {
    public let ticket: ExecutionTicket
    public let contentIdentity: VoxeliaDigest

    init(ticket: ExecutionTicket) throws {
        self.ticket = ticket
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.execution.completion-permit.v1")
        )
        encoder.append(ticket.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}
