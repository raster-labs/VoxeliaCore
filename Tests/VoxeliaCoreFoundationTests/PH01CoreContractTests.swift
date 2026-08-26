// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaSpatial

@Suite("PH01 digest contract")
struct DigestContractTests {
    @Test("digest hex is strict lowercase and round-trips exactly")
    func strictHexRoundTrip() throws {
        let hex = String(repeating: "0a", count: 32)
        let value = try VoxeliaDigest(hex: hex)
        #expect(value.hex == hex)
        #expect(throws: CoreContractError.invalidDigestHex) {
            try VoxeliaDigest(hex: hex.uppercased())
        }
        #expect(throws: CoreContractError.invalidDigestByteCount(actual: 31)) {
            try VoxeliaDigest(bytes: [UInt8](repeating: 0, count: 31))
        }
    }

    @Test("canonical encoding remains pinned to its PH01 golden")
    func canonicalGolden() throws {
        var encoder = try CanonicalDigestEncoder(
            domain: VoxeliaDigestDomain("voxelia.test.identity.v1"))
        encoder.append(UInt32(42))
        encoder.append(Int64(-7))
        try encoder.append(-0.0)
        encoder.append("axis")
        encoder.append(bytes: [0, 1, 255])
        #expect(encoder.finalize().hex == "6e2358c7e93451627abc2a1308976ba08f3f6eff40c38d12f653578f8534647b")
    }

    @Test("domain and type tags prevent ambiguous digest collisions")
    func domainAndTypeSeparation() throws {
        var first = try CanonicalDigestEncoder(domain: VoxeliaDigestDomain("voxelia.test.first.v1"))
        first.append(UInt32(1))
        var second = try CanonicalDigestEncoder(domain: VoxeliaDigestDomain("voxelia.test.second.v1"))
        second.append(UInt32(1))
        var differentType = try CanonicalDigestEncoder(domain: VoxeliaDigestDomain("voxelia.test.first.v1"))
        differentType.append(UInt64(1))
        #expect(first.finalize() != second.finalize())
        #expect(first.finalize() != differentType.finalize())
        var nonFinite = try CanonicalDigestEncoder(domain: VoxeliaDigestDomain("voxelia.test.first.v1"))
        #expect(throws: CoreContractError.nonFiniteCanonicalScalar) {
            try nonFinite.append(Double.nan)
        }
    }

    @Test("opaque identities expose only validated domain and digest")
    func opaqueIdentity() throws {
        let domain = try VoxeliaDigestDomain("voxelia.source.synthetic.v1")
        let first = try VoxeliaOpaqueIdentity(domain: domain, canonicalPayload: [1, 2, 3])
        let second = try VoxeliaOpaqueIdentity(domain: domain, canonicalPayload: [1, 2, 3])
        #expect(first == second)
        #expect(first.description == "voxelia.source.synthetic.v1:\(first.digest.hex)")
        #expect(throws: CoreContractError.invalidDigestDomain) {
            try VoxeliaDigestDomain("Patient Name")
        }
    }
}

@Suite("PH01 checked arithmetic")
struct CheckedArithmeticTests {
    @Test("non-negative products and sums refuse negative operands and overflow")
    func arithmetic() throws {
        #expect(try VoxeliaCheckedArithmetic.product([4, 5, 6], field: "extent") == 120)
        #expect(try VoxeliaCheckedArithmetic.sum([4, 5, 6], field: "offset") == 15)
        #expect(throws: CoreContractError.negativeArithmeticOperand(field: "extent")) {
            try VoxeliaCheckedArithmetic.product([4, -1], field: "extent")
        }
        #expect(throws: CoreContractError.arithmeticOverflow(field: "extent")) {
            try VoxeliaCheckedArithmetic.product([Int.max, 2], field: "extent")
        }
    }
}

@Suite("PH01 refusal registry")
struct RefusalRegistryTests {
    @Test("every PH01 Core and Spatial case resolves through an exhaustive mapping")
    func allCasesResolve() {
        let samples: [any Error] = [
            SpatialContractError.nonFiniteValue(field: .pointX),
            SpatialContractError.invalidElementCount(expected: 16, actual: 15),
            SpatialContractError.nonAffineTransform,
            SpatialContractError.singularTransform,
            SpatialContractError.illConditionedTransform,
            SpatialContractError.inverseResidualExceeded,
            SpatialContractError.zeroLengthVector,
            SpatialContractError.nonUnitVector,
            SpatialContractError.nonOrthonormalFrame,
            SpatialContractError.unexpectedHandedness(expected: .rightHanded, actual: .leftHanded),
            CoreContractError.invalidDigestByteCount(actual: 0),
            CoreContractError.invalidDigestHex,
            CoreContractError.invalidDigestDomain,
            CoreContractError.nonFiniteCanonicalScalar,
            CoreContractError.negativeArithmeticOperand(field: "x"),
            CoreContractError.arithmeticOverflow(field: "x"),
        ]
        #expect(samples.count == VoxeliaRefusalRegistry.all.count)
        for sample in samples {
            #expect(VoxeliaRefusalRegistry.identity(for: sample) != nil)
        }
    }

    @Test("codes are unique, well formed and do not reuse legacy V2 identities")
    func codesAreUniqueAndFresh() {
        let codes = VoxeliaRefusalRegistry.all.map(\.code)
        #expect(Set(codes).count == codes.count)
        for code in codes {
            let pieces = code.split(separator: "-")
            #expect(pieces.count == 3)
            #expect(pieces.first == "VOX")
            #expect(pieces[1].count == 3)
            #expect(pieces[2].count == 3)
            #expect(!code.hasPrefix("V2-"))
        }
    }
}
