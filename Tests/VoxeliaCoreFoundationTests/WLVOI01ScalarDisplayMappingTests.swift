// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaImaging
import VoxeliaRendering

@Suite("WLVOI-01 scalar display mapping")
struct WLVOI01ScalarDisplayMappingTests {
    @Test("LINEAR implements the half-sample formula and width-one threshold")
    func linearAnalyticalVectors() throws {
        let mapping = try WindowMapping(centre: 50, width: 100, function: .linear)
        #expect(try mapping.apply(to: -1) == 0)
        #expect(try mapping.apply(to: 0) == 0)
        #expect(try mapping.apply(to: 49.5) == 0.5)
        #expect(try mapping.apply(to: 99) == 1)
        #expect(try mapping.apply(to: 100) == 1)

        let threshold = try WindowMapping(centre: 10, width: 1, function: .linear)
        #expect(try threshold.apply(to: 9.5) == 0)
        #expect(try threshold.apply(to: 9.500_001) == 1)
        #expect(try threshold.apply(to: 10) == 1)
    }

    @Test("LINEAR_EXACT is symmetric and accepts fractional off-range windows")
    func linearExactAnalyticalVectors() throws {
        let mapping = try WindowMapping(
            centre: 40.25,
            width: 400.5,
            function: .linearExact
        )
        #expect(mapping.centre == 40.25)
        #expect(mapping.width == 400.5)
        #expect(try mapping.apply(to: 40.25) == 0.5)
        #expect(try mapping.apply(to: -160) == 0)
        #expect(try mapping.apply(to: 240.5) == 1)

        let outsideObservedRange = try WindowMapping(
            centre: 1_000,
            width: 2_000,
            function: .linearExact
        )
        #expect(outsideObservedRange.centre == 1_000)
        #expect(outsideObservedRange.width == 2_000)
        #expect(try outsideObservedRange.apply(to: 0) == 0)
    }

    @Test("SIGMOID uses the stable slope-four analytical mapping")
    func sigmoidAnalyticalVectors() throws {
        let mapping = try WindowMapping(centre: 100, width: 20, function: .sigmoid)
        #expect(try mapping.apply(to: 100) == 0.5)
        #expect(abs((try mapping.apply(to: 110)) - 0.880_797_077_977_882_3) < 1e-15)
        #expect(abs((try mapping.apply(to: 90)) - 0.119_202_922_022_117_55) < 1e-15)
        #expect(try mapping.apply(to: 10_000) == 1)
        #expect(try mapping.apply(to: -10_000) == 0)
    }

    @Test("output range and polarity are applied exactly once")
    func outputRangeAndPolarity() throws {
        let output = try ScalarOutputRange(lowerBound: 10, upperBound: 20)
        let normal = try WindowMapping(
            centre: 0,
            width: 2,
            function: .linearExact,
            outputRange: output,
            polarity: .lowValuesDark
        )
        let inverse = try WindowMapping(
            centre: 0,
            width: 2,
            function: .linearExact,
            outputRange: output,
            polarity: .lowValuesBright
        )
        #expect(try normal.apply(to: -1) == 10)
        #expect(try normal.apply(to: 0) == 15)
        #expect(try normal.apply(to: 1) == 20)
        #expect(try inverse.apply(to: -1) == 20)
        #expect(try inverse.apply(to: 0) == 15)
        #expect(try inverse.apply(to: 1) == 10)
    }

    @Test("LUT and scalar-transfer mappings remain distinct non-window forms")
    func lookupAndScalarTransfer() throws {
        let lookup = try ScalarLookupDisplayMapping(
            table: ScalarLookupTable(
                inputOrigin: 0,
                inputStep: 1,
                values: [0, 0.25, 1],
                interpolation: .linear
            ),
            outputRange: .normalized,
            polarity: .lowValuesBright
        )
        let lookupMapping = ScalarDisplayMapping.lookupTable(lookup)
        #expect(lookupMapping.window == nil)
        #expect(try lookupMapping.apply(to: 1) == 0.75)

        let transfer = try ScalarTransferFunction(
            controlPoints: [
                ScalarTransferControlPoint(scalar: -100, output: 0),
                ScalarTransferControlPoint(scalar: 0, output: 0.25),
                ScalarTransferControlPoint(scalar: 100, output: 1),
            ],
            outputRange: .normalized
        )
        let transferMapping = ScalarDisplayMapping.transferFunction(transfer)
        #expect(transferMapping.window == nil)
        #expect(try transferMapping.apply(to: 50) == 0.625)
        #expect(lookupMapping.contentIdentity != transferMapping.contentIdentity)

        let invertedTransfer = try ScalarTransferFunction(
            controlPoints: transfer.controlPoints,
            outputRange: .normalized,
            polarity: .lowValuesBright
        )
        #expect(try invertedTransfer.apply(to: 50) == 0.375)
    }

    @Test("LUT entries must be normalized into their declared output range")
    func lookupNormalizationBoundary() throws {
        #expect(throws: ScalarPresentationContractError.lookupOutputOutOfRange(index: 1)) {
            try ScalarLookupDisplayMapping(
                table: ScalarLookupTable(
                    inputOrigin: 0,
                    inputStep: 1,
                    values: [0, 4_095],
                    interpolation: .linear
                ),
                outputRange: .normalized
            )
        }
        let normalized = try ScalarLookupDisplayMapping(
            table: ScalarLookupTable(
                inputOrigin: 0,
                inputStep: 1,
                values: [0, 1],
                interpolation: .linear
            ),
            outputRange: .normalized
        )
        #expect(try normalized.apply(to: 0.5) == 0.5)
    }

    @Test("mapping numeric invariants refuse invalid inputs deterministically")
    func refusals() throws {
        #expect(throws: ScalarPresentationContractError.invalidWindowWidth) {
            try WindowMapping(centre: 0, width: 0.5, function: .linear)
        }
        #expect(throws: ScalarPresentationContractError.invalidWindowWidth) {
            try WindowMapping(centre: 0, width: 0, function: .linearExact)
        }
        #expect(throws: ScalarPresentationContractError.nonFiniteWindow) {
            try WindowMapping(centre: .infinity, width: 1, function: .sigmoid)
        }
        #expect(throws: ScalarPresentationContractError.invalidOutputRange) {
            try ScalarOutputRange(lowerBound: 1, upperBound: 1)
        }
        #expect(throws: ScalarPresentationContractError.nonFiniteMappingInput) {
            try WindowMapping(centre: 0, width: 1, function: .linear).apply(to: .nan)
        }
        #expect(ScalarPresentationRefusalRegistry.all.count == 17)
        #expect(
            Set(ScalarPresentationRefusalRegistry.all.map(\.code)).count
                == ScalarPresentationRefusalRegistry.all.count
        )
    }
}
