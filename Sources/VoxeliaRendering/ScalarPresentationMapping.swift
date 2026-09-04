// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum PresentationMappingOriginClassification: UInt8, Hashable, Sendable {
    case sourceDefined = 0
    case catalogueDefined = 1
    case userDefined = 2
    case restoredDefault = 3
}

public enum PresentationMappingFidelity: UInt8, Hashable, Sendable {
    case exact = 0
    case approximate = 1
}

/// Generic origin retained by Core without exposing the vocabulary of the
/// source, catalogue, or consuming product that created it.
public struct PresentationMappingOrigin: Hashable, Sendable {
    public let classification: PresentationMappingOriginClassification
    public let provenance: ScalarProvenanceIdentity
    public let contentIdentity: VoxeliaDigest

    public init(
        classification: PresentationMappingOriginClassification,
        provenance: ScalarProvenanceIdentity
    ) throws {
        self.classification = classification
        self.provenance = provenance
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.presentation-mapping-origin.v1")
        )
        encoder.append(classification.rawValue)
        encoder.append(provenance.digest)
        contentIdentity = encoder.finalize()
    }
}

/// Declares the scalar coordinate consumed by the optional 3D RGBA/opacity
/// material mapping. It remains distinct from scalar display/VOI output.
public enum RenderMaterialScalarBinding: Hashable, Sendable {
    /// Control-point scalars are already in the calibrated value domain.
    case calibratedValue
    /// Control-point scalars are anchored to a reference window. Resolving an
    /// active window re-parameterises only their scalar coordinates.
    case windowRelative(reference: WindowMapping)
}

public struct RenderMaterialMapping: Hashable, Sendable {
    public let transferFunction: RenderTransferFunction
    public let scalarBinding: RenderMaterialScalarBinding
    /// Optional shading confidence the material's author declares for the
    /// physical-gradient headlight. Absent keeps the v1 identity and the
    /// historical hard shading.
    public let headlightPolicy: RenderHeadlightPolicy?
    public let contentIdentity: VoxeliaDigest

    public init(
        transferFunction: RenderTransferFunction,
        scalarBinding: RenderMaterialScalarBinding
    ) throws {
        try self.init(
            transferFunction: transferFunction,
            scalarBinding: scalarBinding,
            headlightPolicy: nil
        )
    }

    public init(
        transferFunction: RenderTransferFunction,
        scalarBinding: RenderMaterialScalarBinding,
        headlightPolicy: RenderHeadlightPolicy?
    ) throws {
        self.transferFunction = transferFunction
        self.scalarBinding = scalarBinding
        self.headlightPolicy = headlightPolicy
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(
                headlightPolicy == nil
                    ? "voxelia.rendering.material-mapping.v1"
                    : "voxelia.rendering.material-mapping.v2"
            )
        )
        encoder.append(transferFunction.contentIdentity)
        switch scalarBinding {
        case .calibratedValue:
            encoder.append(UInt8(0))
        case .windowRelative(let reference):
            encoder.append(UInt8(1))
            encoder.append(reference.contentIdentity)
        }
        if let headlightPolicy {
            encoder.append(headlightPolicy.contentIdentity)
        }
        contentIdentity = encoder.finalize()
    }

    /// Resolves the material for the existing scalar-domain renderer. The
    /// display mapping and material remain independently represented in the
    /// containing presentation mapping.
    public func resolvedTransferFunction(
        for displayMapping: ScalarDisplayMapping
    ) throws -> RenderTransferFunction {
        switch scalarBinding {
        case .calibratedValue:
            return transferFunction
        case .windowRelative(let reference):
            guard case .window(let active) = displayMapping else {
                throw ScalarPresentationContractError.windowRelativeMaterialRequiresWindow
            }
            guard active.function == reference.function else {
                throw ScalarPresentationContractError.windowRelativeMaterialFunctionMismatch
            }
            let scale = active.width / reference.width
            let points = try transferFunction.controlPoints.enumerated().map { index, point in
                let scalar = active.centre + (point.scalar - reference.centre) * scale
                guard scalar.isFinite else {
                    throw ScalarPresentationContractError.nonFiniteResolvedMaterialControlPoint(
                        index: index
                    )
                }
                return RenderTransferControlPoint(scalar: scalar, value: point.value)
            }
            return try RenderTransferFunction(controlPoints: points)
        }
    }
}

/// Complete domain-neutral presentation mapping. Scalar display/VOI
/// mathematics and optional 3D RGBA/opacity material are deliberately separate.
public struct ScalarPresentationMapping: Hashable, Sendable {
    public let displayMapping: ScalarDisplayMapping
    public let materialMapping: RenderMaterialMapping?
    public let origin: PresentationMappingOrigin
    public let fidelity: PresentationMappingFidelity
    public let contentIdentity: VoxeliaDigest

    public init(
        displayMapping: ScalarDisplayMapping,
        materialMapping: RenderMaterialMapping?,
        origin: PresentationMappingOrigin,
        fidelity: PresentationMappingFidelity
    ) throws {
        if let materialMapping {
            _ = try materialMapping.resolvedTransferFunction(for: displayMapping)
        }
        self.displayMapping = displayMapping
        self.materialMapping = materialMapping
        self.origin = origin
        self.fidelity = fidelity
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-presentation-mapping.v1")
        )
        encoder.append(displayMapping.contentIdentity)
        encoder.append(materialMapping != nil)
        if let materialMapping { encoder.append(materialMapping.contentIdentity) }
        encoder.append(origin.contentIdentity)
        encoder.append(fidelity.rawValue)
        contentIdentity = encoder.finalize()
    }

    public var window: WindowMapping? { displayMapping.window }

    public func resolvedMaterialTransferFunction() throws -> RenderTransferFunction? {
        try materialMapping?.resolvedTransferFunction(for: displayMapping)
    }
}
