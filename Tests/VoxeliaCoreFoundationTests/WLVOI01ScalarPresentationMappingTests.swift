// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering

@Suite("WLVOI-01 composite scalar presentation mapping")
struct WLVOI01ScalarPresentationMappingTests {
    private func opaque(_ domain: String, _ label: String) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: Array(label.utf8)
        )
    }

    private func origin(
        _ classification: PresentationMappingOriginClassification,
        _ label: String
    ) throws -> PresentationMappingOrigin {
        try PresentationMappingOrigin(
            classification: classification,
            provenance: ScalarProvenanceIdentity(
                opaqueIdentity: opaque("voxelia.tests.wlvoi.mapping-origin.v1", label)
            )
        )
    }

    private func materialTransfer() throws -> RenderTransferFunction {
        try RenderTransferFunction(controlPoints: [
            RenderTransferControlPoint(
                scalar: -500,
                value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
            ),
            RenderTransferControlPoint(
                scalar: 400,
                value: RenderLinearRGBA(red: 0.8, green: 0.7, blue: 0.6, opacity: 0.4)
            ),
            RenderTransferControlPoint(
                scalar: 1_300,
                value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
            ),
        ])
    }

    @Test("calibrated material remains independent of scalar display mapping")
    func calibratedMaterial() throws {
        let transfer = try materialTransfer()
        let display = ScalarDisplayMapping.window(
            try WindowMapping(centre: 40, width: 400, function: .linear)
        )
        let mapping = try ScalarPresentationMapping(
            displayMapping: display,
            materialMapping: RenderMaterialMapping(
                transferFunction: transfer,
                scalarBinding: .calibratedValue
            ),
            origin: origin(.catalogueDefined, "calibrated"),
            fidelity: .exact
        )
        #expect(mapping.window?.centre == 40)
        #expect(try mapping.resolvedMaterialTransferFunction() == transfer)
    }

    @Test("window-relative material rebinds scalar coordinates without conflating W/L")
    func windowRelativeMaterial() throws {
        let reference = try WindowMapping(centre: 400, width: 1_800, function: .linear)
        let active = try WindowMapping(centre: 600, width: 2_000, function: .linear)
        let mapping = try ScalarPresentationMapping(
            displayMapping: .window(active),
            materialMapping: RenderMaterialMapping(
                transferFunction: materialTransfer(),
                scalarBinding: .windowRelative(reference: reference)
            ),
            origin: origin(.userDefined, "adjusted"),
            fidelity: .exact
        )
        let optionalResolved = try mapping.resolvedMaterialTransferFunction()
        let resolved = try #require(optionalResolved)
        #expect(resolved.controlPoints.map(\.scalar) == [-400, 600, 1_600])
        #expect(resolved.controlPoints[1].value.opacity == 0.4)
        #expect(mapping.displayMapping == .window(active))
        #expect(mapping.materialMapping?.transferFunction == (try materialTransfer()))
        #expect(mapping.materialMapping != nil)

        let displayOnly = try ScalarPresentationMapping(
            displayMapping: .window(active),
            materialMapping: nil,
            origin: origin(.userDefined, "display-only"),
            fidelity: .exact
        )
        #expect(displayOnly.displayMapping == mapping.displayMapping)
        #expect(displayOnly.materialMapping == nil)
        #expect(try displayOnly.resolvedMaterialTransferFunction() == nil)
    }

    @Test("window-relative material refuses LUT-only and incompatible window semantics")
    func materialBindingRefusals() throws {
        let reference = try WindowMapping(centre: 0, width: 100, function: .linear)
        let material = try RenderMaterialMapping(
            transferFunction: materialTransfer(),
            scalarBinding: .windowRelative(reference: reference)
        )
        let lookup = try ScalarLookupDisplayMapping(
            table: ScalarLookupTable(
                inputOrigin: 0,
                inputStep: 1,
                values: [0, 1],
                interpolation: .linear
            ),
            outputRange: .normalized
        )
        #expect(throws: ScalarPresentationContractError.windowRelativeMaterialRequiresWindow) {
            try ScalarPresentationMapping(
                displayMapping: .lookupTable(lookup),
                materialMapping: material,
                origin: origin(.sourceDefined, "lut"),
                fidelity: .exact
            )
        }
        #expect(throws: ScalarPresentationContractError.windowRelativeMaterialFunctionMismatch) {
            try ScalarPresentationMapping(
                displayMapping: .window(
                    WindowMapping(centre: 0, width: 100, function: .linearExact)
                ),
                materialMapping: material,
                origin: origin(.sourceDefined, "mismatch"),
                fidelity: .exact
            )
        }
    }

    @Test("origin provenance and fidelity participate in immutable identity")
    func provenanceAndFidelityIdentity() throws {
        let display = ScalarDisplayMapping.window(
            try WindowMapping(centre: 50, width: 300, function: .sigmoid)
        )
        let exact = try ScalarPresentationMapping(
            displayMapping: display,
            materialMapping: nil,
            origin: origin(.sourceDefined, "candidate-a"),
            fidelity: .exact
        )
        let approximate = try ScalarPresentationMapping(
            displayMapping: display,
            materialMapping: nil,
            origin: origin(.sourceDefined, "candidate-a"),
            fidelity: .approximate
        )
        let otherOrigin = try ScalarPresentationMapping(
            displayMapping: display,
            materialMapping: nil,
            origin: origin(.userDefined, "candidate-a"),
            fidelity: .exact
        )
        #expect(exact.contentIdentity != approximate.contentIdentity)
        #expect(exact.contentIdentity != otherOrigin.contentIdentity)
    }
}
