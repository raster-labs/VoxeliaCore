// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

public enum InteractionContractError: Error, Equatable, Sendable {
    case invalidEpoch
    case epochOverflow
    case invalidRevision
    case revisionOverflow
    case gestureAlreadyActive
    case gestureNotActive
    case sessionIdentityMismatch
    case gestureIdentityMismatch
    case epochMismatch
    case staleRevision
    case revisionMismatch
    case intentMismatch
    case sessionClosed
}
