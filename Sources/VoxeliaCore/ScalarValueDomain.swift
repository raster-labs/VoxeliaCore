// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCore requires Apple Silicon ARM64.")
#endif

/// Domain-neutral identity for the meaning and coordinate system of a scalar
/// value. The creating layer retains the vocabulary behind the opaque seed.
public struct ScalarValueDomainIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.core.scalar-value-domain.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

/// Domain-neutral unit identity. Core compares identities but does not assign
/// product, acquisition, or clinical meaning to them.
public struct ScalarUnitIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.core.scalar-unit.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

/// Opaque, payload-free provenance identity for a scalar transform or mapping.
public struct ScalarProvenanceIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.core.scalar-provenance.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

/// Immutable descriptor shared by value-transform, presentation, and
/// compatibility layers without importing an outward domain vocabulary.
public struct ScalarValueDomainDescriptor: Hashable, Sendable {
    public let identity: ScalarValueDomainIdentity
    public let unit: ScalarUnitIdentity?
    public let provenance: ScalarProvenanceIdentity?
    public let contentIdentity: VoxeliaDigest

    public init(
        identity: ScalarValueDomainIdentity,
        unit: ScalarUnitIdentity?,
        provenance: ScalarProvenanceIdentity?
    ) throws {
        self.identity = identity
        self.unit = unit
        self.provenance = provenance
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.core.scalar-value-domain-descriptor.v1")
        )
        encoder.append(identity.digest)
        encoder.append(unit != nil)
        if let unit { encoder.append(unit.digest) }
        encoder.append(provenance != nil)
        if let provenance { encoder.append(provenance.digest) }
        contentIdentity = encoder.finalize()
    }
}
