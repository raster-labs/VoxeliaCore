// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaExecution

/// Backend-neutral identity and pixel contract for one live presentation
/// surface. Platform objects such as CAMetalLayer stay in the backend target.
public struct RenderPresentationTargetDescriptor: Hashable, Sendable {
    public let surfaceIdentity: RenderPresentationSurfaceIdentity
    public let viewport: RenderViewport
    public let outputProfile: RenderOutputProfile
    public let contentIdentity: VoxeliaDigest

    public init(
        surfaceIdentity: RenderPresentationSurfaceIdentity,
        viewport: RenderViewport,
        outputProfile: RenderOutputProfile
    ) throws {
        self.surfaceIdentity = surfaceIdentity
        self.viewport = viewport
        self.outputProfile = outputProfile
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-target.v1")
        )
        encoder.append(surfaceIdentity.digest)
        encoder.append(UInt64(viewport.columns))
        encoder.append(UInt64(viewport.rows))
        encoder.append(outputProfile.colorEncoding.rawValue)
        encoder.append(outputProfile.componentEncoding.rawValue)
        contentIdentity = encoder.finalize()
    }
}

/// Exact semantic lease created only after the latest completed generation is
/// admitted by the presentation authority. The backend binds its ephemeral
/// drawable to this value and must not expose the drawable as reusable state.
public struct RenderPresentationTargetLeaseDescriptor: Hashable, Sendable {
    public let target: RenderPresentationTargetDescriptor
    public let permit: RenderPresentationPermit
    public let sessionIdentity: ExecutionSessionIdentity
    public let generation: ExecutionGeneration
    public let requestIdentity: VoxeliaDigest
    public let resultIdentity: VoxeliaDigest
    public let contentIdentity: VoxeliaDigest

    public init(
        target: RenderPresentationTargetDescriptor,
        permit: RenderPresentationPermit
    ) throws {
        guard permit.surfaceIdentity == target.surfaceIdentity else {
            throw RenderingContractError.presentationSurfaceMismatch
        }
        let result = permit.completion.result
        guard result.viewport == target.viewport else {
            throw RenderingContractError.presentationTargetViewportMismatch
        }
        guard result.outputProfile == target.outputProfile else {
            throw RenderingContractError.presentationTargetProfileMismatch
        }
        guard case .presentationCompleted = result.output else {
            throw RenderingContractError.presentationTargetRequiresPresentationOnly
        }
        self.target = target
        self.permit = permit
        sessionIdentity = permit.completion.permit.ticket.sessionIdentity
        generation = permit.completion.permit.ticket.generation
        requestIdentity = result.requestIdentity
        resultIdentity = result.contentIdentity
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-target-lease.v1")
        )
        encoder.append(target.contentIdentity)
        encoder.append(permit.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}
