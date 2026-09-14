// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaExecution

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

/// Workloads carry their own complete immutable identity; scheduling owns no
/// scene, sampler, modality or backend policy.
public protocol RenderWorkloadRequest: Sendable {
  var contentIdentity: VoxeliaDigest { get }
}

extension RenderRequest: RenderWorkloadRequest {}
extension ScalarPlaneRenderRequest: RenderWorkloadRequest {}
extension ScalarRasterRenderRequest: RenderWorkloadRequest {}

public typealias ScheduledRenderRequest = ScheduledRenderWorkload<RenderRequest>
public typealias ScheduledScalarPlaneRequest = ScheduledRenderWorkload<ScalarPlaneRenderRequest>
public typealias ScheduledScalarRasterRequest = ScheduledRenderWorkload<ScalarRasterRenderRequest>

/// One ticket-binding implementation for volume and scalar-plane requests.
public struct ScheduledRenderWorkload<Request: RenderWorkloadRequest>: Sendable {
  public let ticket: ExecutionTicket
  public let request: Request
  public let contentIdentity: VoxeliaDigest

  public init(ticket: ExecutionTicket, request: Request) throws {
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

extension ScheduledRenderWorkload: Equatable where Request: Equatable {}
extension ScheduledRenderWorkload: Hashable where Request: Hashable {}

public struct CompletedRenderExecution: Hashable, Sendable {
  public let permit: ExecutionCompletionPermit
  public let result: RenderExecutionResult
  public let contentIdentity: VoxeliaDigest

  public init(permit: ExecutionCompletionPermit, result: RenderResult) throws {
    try self.init(permit: permit, result: .volume(result))
  }

  public init(permit: ExecutionCompletionPermit, result: ScalarPlaneExecutionResult) throws {
    try self.init(permit: permit, result: .scalarPlane(result))
  }

  public init(permit: ExecutionCompletionPermit, result: RenderExecutionResult) throws {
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
