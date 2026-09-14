// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

/// Generic provenance; no modality, anatomy or source-format meaning is inferred.
public enum ScalarFieldProvenance: Hashable, Sendable {
    case source
    case derived(parentField: VoxeliaDigest, operation: VoxeliaOpaqueIdentity)
}

/// A field shares NativeScalarVolume storage and binds its derivation separately
/// from voxel content. Derived fields retain identities, not parent byte buffers.
///
/// Ingress owners create source fields only from admitted original data. Core
/// cannot authenticate that assertion from bytes alone. Downstream consumers
/// can require a source field instead of accidentally using a derived field.
public struct ScalarImageField: Hashable, Sendable {
    public let volume: NativeScalarVolume
    public let sourceIdentity: VoxeliaOpaqueIdentity
    public let sourceContentIdentity: VoxeliaDigest
    public let provenance: ScalarFieldProvenance
    public let fieldIdentity: VoxeliaDigest

    public init(sourceVolume: NativeScalarVolume) throws {
        try self.init(volume: sourceVolume, sourceIdentity: sourceVolume.sourceIdentity,
                      sourceContentIdentity: sourceVolume.contentIdentity, provenance: .source)
    }

    /// The operation owner supplies the result and its complete, versioned
    /// parameter identity. This never promotes a derivative back to source.
    public func deriving(
        _ result: NativeScalarVolume, operation: VoxeliaOpaqueIdentity
    ) throws -> ScalarImageField {
        try ScalarImageField(
            volume: result, sourceIdentity: sourceIdentity,
            sourceContentIdentity: sourceContentIdentity,
            provenance: .derived(parentField: fieldIdentity, operation: operation))
    }

    public func requireSourceVolume() throws -> NativeScalarVolume {
        guard case .source = provenance else { throw ImagingContractError.sourceFieldRequired }
        return volume
    }

    private init(
        volume: NativeScalarVolume, sourceIdentity: VoxeliaOpaqueIdentity,
        sourceContentIdentity: VoxeliaDigest, provenance: ScalarFieldProvenance
    ) throws {
        self.volume = volume
        self.sourceIdentity = sourceIdentity
        self.sourceContentIdentity = sourceContentIdentity
        self.provenance = provenance
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-field.v1"))
        encoder.append(volume.contentIdentity)
        encoder.append(volume.sourceIdentity.digest)
        encoder.append(sourceIdentity.digest)
        encoder.append(sourceContentIdentity)
        switch provenance {
        case .source:
            encoder.append("source")
        case let .derived(parentField, operation):
            encoder.append("derived")
            encoder.append(parentField)
            encoder.append(operation.digest)
        }
        fieldIdentity = encoder.finalize()
    }
}
