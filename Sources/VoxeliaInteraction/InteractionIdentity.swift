// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct InteractionSessionIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.session.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

public struct InteractionGestureIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.gesture.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

public struct InteractionEpoch: Hashable, Comparable, Sendable {
    public let rawValue: UInt64

    public init(_ rawValue: UInt64) throws {
        guard rawValue > 0 else { throw InteractionContractError.invalidEpoch }
        self.rawValue = rawValue
    }

    public func advanced() throws -> InteractionEpoch {
        let (next, overflow) = rawValue.addingReportingOverflow(1)
        guard !overflow else { throw InteractionContractError.epochOverflow }
        return try InteractionEpoch(next)
    }

    public static func < (lhs: InteractionEpoch, rhs: InteractionEpoch) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct InteractionRevision: Hashable, Comparable, Sendable {
    public let rawValue: UInt64

    public init(_ rawValue: UInt64) throws {
        guard rawValue > 0 else { throw InteractionContractError.invalidRevision }
        self.rawValue = rawValue
    }

    public func advanced() throws -> InteractionRevision {
        let (next, overflow) = rawValue.addingReportingOverflow(1)
        guard !overflow else { throw InteractionContractError.revisionOverflow }
        return try InteractionRevision(next)
    }

    public static func < (lhs: InteractionRevision, rhs: InteractionRevision) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
