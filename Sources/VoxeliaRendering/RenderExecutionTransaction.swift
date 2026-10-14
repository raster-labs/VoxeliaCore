// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaExecution

public struct ScheduledRenderRequest: Hashable, Sendable {
    public let ticket: ExecutionTicket
    public let request: RenderRequest
    public let contentIdentity: VoxeliaDigest

    public init(ticket: ExecutionTicket, request: RenderRequest) throws {
        do {
            try ticket.validate(workloadIdentity: request.contentIdentity)
        } catch ExecutionContractError.ticketWorkloadIdentityMismatch {
            throw RenderingContractError.executionTicketWorkloadMismatch
        }
        self.ticket = ticket
        self.request = request
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scheduled-request.v1")
        )
        encoder.append(ticket.contentIdentity)
        encoder.append(request.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}

public struct CompletedRenderExecution: Hashable, Sendable {
    public let permit: ExecutionCompletionPermit
    public let result: RenderResult
    public let contentIdentity: VoxeliaDigest

    public init(permit: ExecutionCompletionPermit, result: RenderResult) throws {
        guard permit.ticket.workloadIdentity == result.requestIdentity else {
            throw RenderingContractError.executionResultWorkloadMismatch
        }
        self.permit = permit
        self.result = result
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.completed-execution.v1")
        )
        encoder.append(permit.contentIdentity)
        encoder.append(result.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}
