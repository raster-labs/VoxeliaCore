// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCPU

@Suite("PH03 transfer classification and compositing")
struct PH03TransferAndCompositingTests {
    @Test("classification is endpoint-exact, clamped and piecewise linear")
    func exactClassification() throws {
        let function = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (100, 1, 0.5, 0.25, 1)
        )
        #expect(try function.classify(-1) == ReferenceRGBA(red: 0, green: 0, blue: 0, opacity: 0))
        #expect(try function.classify(100) == ReferenceRGBA(red: 1, green: 0.5, blue: 0.25, opacity: 1))
        #expect(try function.classify(200) == function.classify(100))
        #expect(try function.classify(25) == ReferenceRGBA(red: 0.25, green: 0.125, blue: 0.0625, opacity: 0.25))
        #expect(throws: CPUContractError.nonFiniteClassificationScalar) {
            try function.classify(.infinity)
        }
    }

    @Test("malformed transfer functions refuse without repair")
    func transferRefusals() throws {
        let black = try ReferenceRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        #expect(throws: CPUContractError.tooFewTransferControlPoints(observed: 1)) {
            try ReferenceTransferFunction(
                controlPoints: [.init(scalar: 0, value: black)]
            )
        }
        #expect(throws: CPUContractError.transferScalarsNotStrictlyIncreasing(index: 1)) {
            try ReferenceTransferFunction(
                controlPoints: [
                    .init(scalar: 0, value: black),
                    .init(scalar: 0, value: black),
                ]
            )
        }
        #expect(throws: CPUContractError.transferChannelOutOfRange(index: 0)) {
            try ReferenceRGBA(red: 1.01, green: 0, blue: 0, opacity: 1)
        }
    }

    @Test("opacity correction makes a constant slab step-invariant")
    func constantSlabAnalytic() throws {
        let classified = try ReferenceRGBA(red: 0.8, green: 0.4, blue: 0.2, opacity: 0.25)
        var fourSteps = ReferencePremultipliedRGBA.transparent
        for _ in 0..<4 {
            try fourSteps.composite(classified, sampleLength: 1, referenceLength: 1)
        }
        var oneStep = ReferencePremultipliedRGBA.transparent
        try oneStep.composite(classified, sampleLength: 4, referenceLength: 1)
        let expectedOpacity = 1 - 0.75 * 0.75 * 0.75 * 0.75
        #expect(abs(fourSteps.opacity - expectedOpacity) < 1e-15)
        #expect(abs(oneStep.opacity - expectedOpacity) < 1e-15)
        #expect(abs(fourSteps.red - 0.8 * expectedOpacity) < 1e-15)
        #expect(fourSteps == oneStep)
    }

    @Test("display encoding has fixed IEC sRGB and alpha code values")
    func displayEncoding() throws {
        #expect(ReferenceDisplayEncoding.sRGB8(fromLinear: 0) == 0)
        #expect(ReferenceDisplayEncoding.sRGB8(fromLinear: 0.5) == 188)
        #expect(ReferenceDisplayEncoding.sRGB8(fromLinear: 1) == 255)
        var pixel = ReferencePremultipliedRGBA.transparent
        try pixel.composite(
            ReferenceRGBA(red: 0.5, green: 0, blue: 1, opacity: 0.5),
            sampleLength: 1,
            referenceLength: 1
        )
        #expect(ReferenceDisplayEncoding.rgba8(pixel) == [137, 0, 188, 128])
    }
}
