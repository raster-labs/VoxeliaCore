// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging

@Suite("WLVOI-01 scalar value transformation")
struct WLVOI01ScalarValueTransformTests {
    private func opaque(_ domain: String, _ label: String) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(
            domain: try VoxeliaDigestDomain(domain),
            canonicalPayload: Array(label.utf8)
        )
    }

    private func domain(_ label: String) throws -> ScalarValueDomainDescriptor {
        try ScalarValueDomainDescriptor(
            identity: ScalarValueDomainIdentity(
                opaqueIdentity: opaque("voxelia.tests.wlvoi.value-domain.v1", label)
            ),
            unit: ScalarUnitIdentity(
                opaqueIdentity: opaque("voxelia.tests.wlvoi.scalar-unit.v1", "unit")
            ),
            provenance: ScalarProvenanceIdentity(
                opaqueIdentity: opaque("voxelia.tests.wlvoi.provenance.v1", label)
            )
        )
    }

    @Test("opaque domain unit and provenance identities are deterministic and separated")
    func domainIdentityContract() throws {
        let repeated = try domain("stored")
        let different = try domain("calibrated")
        #expect(repeated == (try domain("stored")))
        #expect(repeated != different)
        #expect(repeated.identity.digest != repeated.unit?.digest)
        #expect(repeated.identity.digest != repeated.provenance?.digest)
        #expect(repeated.contentIdentity != different.contentIdentity)
    }

    @Test("identity affine and lookup transforms produce deterministic scalar values")
    func transforms() throws {
        #expect(try ScalarValueTransform.identity.apply(toStoredValue: -7) == -7)

        let affine = try ScalarAffineValueTransform(scale: 2.5, offset: -100)
        #expect(try affine.apply(to: 40) == 0)
        #expect(
            try ScalarAffineValueTransform(
                LinearCalibration(slope: 2.5, intercept: -100)
            ) == affine
        )

        let nearest = try ScalarLookupTable(
            inputOrigin: -1,
            inputStep: 2,
            values: [10, 20, 50],
            interpolation: .nearest
        )
        #expect(try nearest.apply(to: -100) == 10)
        #expect(try nearest.apply(to: 0) == 20)
        #expect(try nearest.apply(to: 100) == 50)

        let linear = try ScalarLookupTable(
            inputOrigin: 0,
            inputStep: 10,
            values: [0, 20, 60],
            interpolation: .linear
        )
        #expect(try linear.apply(to: 5) == 10)
        #expect(try linear.apply(to: 15) == 40)
    }

    @Test("stored exclusion is evaluated before the selected value transform")
    func paddingBeforeTransform() throws {
        let pipeline = try ScalarValuePipeline(
            inputDomain: domain("stored"),
            outputDomain: domain("calibrated"),
            transform: .affine(ScalarAffineValueTransform(scale: 2, offset: 1_000)),
            storedValueExclusion: ScalarStoredValueExclusion(
                inclusiveLowerBound: -2,
                upperBound: 2
            ),
            provenance: ScalarProvenanceIdentity(
                opaqueIdentity: opaque("voxelia.tests.wlvoi.pipeline.v1", "affine")
            )
        )
        #expect(try pipeline.apply(toStoredValue: 0) == nil)
        #expect(try pipeline.apply(toStoredValue: 3) == 1_006)
        #expect(try pipeline.apply(toStoredValue: -3) == 994)
    }

    @Test("invalid transforms and exclusions have stable exhaustive refusals")
    func refusals() throws {
        #expect(throws: ScalarValueTransformContractError.zeroAffineScale) {
            try ScalarAffineValueTransform(scale: 0, offset: 0)
        }
        #expect(throws: ScalarValueTransformContractError.nonFiniteAffineTransform) {
            try ScalarAffineValueTransform(scale: .nan, offset: 0)
        }
        #expect(throws: ScalarValueTransformContractError.emptyLookupTable) {
            try ScalarLookupTable(
                inputOrigin: 0,
                inputStep: 1,
                values: [],
                interpolation: .linear
            )
        }
        #expect(throws: ScalarValueTransformContractError.invalidLookupInputStep) {
            try ScalarLookupTable(
                inputOrigin: 0,
                inputStep: 0,
                values: [0],
                interpolation: .nearest
            )
        }
        #expect(throws: ScalarValueTransformContractError.invertedStoredValueExclusion) {
            try ScalarStoredValueExclusion(inclusiveLowerBound: 2, upperBound: 1)
        }
        #expect(ScalarValueTransformRefusalRegistry.all.count == 9)
        #expect(
            Set(ScalarValueTransformRefusalRegistry.all.map(\.code)).count
                == ScalarValueTransformRefusalRegistry.all.count
        )
        #expect(
            ScalarValueTransformRefusalRegistry.identity(for: .nonFiniteTransformInput)
                == ScalarValueTransformRefusalRegistry.all[6]
        )
    }
}
