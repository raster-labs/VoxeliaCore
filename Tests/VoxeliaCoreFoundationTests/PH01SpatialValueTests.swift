// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaSpatial

@Suite("PH01 finite spatial values")
struct FiniteSpatialValueTests {
    @Test("points and vectors canonicalize signed zero and reject non-finite input")
    func finiteValues() throws {
        let point = try FinitePoint3D(x: -0.0, y: 2, z: -3)
        #expect(point.x.bitPattern == 0)
        let nonFiniteValues = [Double.nan, .infinity, -.infinity]
        for value in nonFiniteValues {
            #expect(throws: SpatialContractError.nonFiniteValue(field: .pointX)) {
                try FinitePoint3D(x: value, y: 0, z: 0)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .pointY)) {
                try FinitePoint3D(x: 0, y: value, z: 0)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .pointZ)) {
                try FinitePoint3D(x: 0, y: 0, z: value)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .vectorX)) {
                try FiniteVector3D(x: value, y: 0, z: 0)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .vectorY)) {
                try FiniteVector3D(x: 0, y: value, z: 0)
            }
            #expect(throws: SpatialContractError.nonFiniteValue(field: .vectorZ)) {
                try FiniteVector3D(x: 0, y: 0, z: value)
            }
        }

        for exponent in stride(from: -300, through: 300, by: 25) {
            let scale = pow(10, Double(exponent))
            let vector = try FiniteVector3D(x: 3 * scale, y: -4 * scale, z: 0)
            let direction = try vector.normalized()
            #expect(abs(direction.x - 0.6) < 1e-15)
            #expect(abs(direction.y + 0.8) < 1e-15)
            #expect(direction.z.bitPattern == 0)
        }
    }

    @Test("stable normalization handles huge finite vectors without intermediate overflow")
    func stableNormalization() throws {
        let direction = try FiniteVector3D(
            x: Double.greatestFiniteMagnitude,
            y: Double.greatestFiniteMagnitude,
            z: 0
        ).normalized()
        #expect(abs(direction.x - 1 / 2.0.squareRoot()) < 1e-15)
        #expect(abs(direction.y - 1 / 2.0.squareRoot()) < 1e-15)
        #expect(throws: SpatialContractError.zeroLengthVector) {
            try FiniteVector3D(x: 0, y: 0, z: 0).normalized()
        }
    }
}

@Suite("PH01 affine transforms")
struct AffineTransformTests {
    @Test("non-affine, singular and ill-conditioned transforms refuse")
    func rejectsNonAffineAndSingular() {
        #expect(throws: SpatialContractError.nonAffineTransform) {
            try AffineTransform3D(rowMajor: [
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                0, 0, 1, 1,
            ])
        }
        #expect(throws: SpatialContractError.singularTransform) {
            try AffineTransform3D(rowMajor: [
                1, 0, 0, 0,
                0, 0, 0, 0,
                0, 0, 1, 0,
                0, 0, 0, 1,
            ])
        }
        #expect(throws: SpatialContractError.illConditionedTransform) {
            try AffineTransform3D(rowMajor: [
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1e-12, 0,
                0, 0, 0, 1,
            ])
        }
        #expect(throws: SpatialContractError.nonFiniteValue(field: .transformedPoint)) {
            let scale = try AffineTransform3D(rowMajor: [
                1e200, 0, 0, 0,
                0, 1e200, 0, 0,
                0, 0, 1e200, 0,
                0, 0, 0, 1,
            ])
            let point = try FinitePoint3D(x: 1e200, y: 0, z: 0)
            _ = try scale.transform(point)
        }
    }

    @Test("validated inverse composes to identity within the published residual bound")
    func inverseRoundTripResidual() throws {
        let angles = [0.0, 0.125, 0.5, 1.0, 2.5]
        let scales = [(0.25, 0.5, 1.25), (1.0, 1.0, 1.0), (2.0, 3.0, 4.0)]
        let translations = [(0.0, 0.0, 0.0), (15.0, -8.0, 4.0), (-1e6, 3e5, 27.0)]
        for angle in angles {
            for scale in scales {
                for translation in translations {
                    let cosine = cos(angle)
                    let sine = sin(angle)
                    let transform = try AffineTransform3D(rowMajor: [
                        cosine * scale.0, -sine * scale.1, 0, translation.0,
                        sine * scale.0, cosine * scale.1, 0, translation.1,
                        0, 0, scale.2, translation.2,
                        0, 0, 0, 1,
                    ])
                    let inverse = try transform.inverted()
                    try expectIdentity(try transform.concatenating(inverse))
                    try expectIdentity(try inverse.concatenating(transform))

                    let point = try FinitePoint3D(x: 1.25, y: -9.5, z: 3.75)
                    let recovered = try inverse.transform(transform.transform(point))
                    #expect(relativeError(recovered.x, point.x) < 1e-9)
                    #expect(relativeError(recovered.y, point.y) < 1e-9)
                    #expect(relativeError(recovered.z, point.z) < 1e-9)
                }
            }
        }
    }

    private func expectIdentity(_ transform: AffineTransform3D) throws {
        for row in 0..<4 {
            for column in 0..<4 {
                let expected = row == column ? 1.0 : 0.0
                let actual = try #require(transform.element(row: row, column: column))
                #expect(abs(actual - expected) < 1e-9)
            }
        }
    }

    private func relativeError(_ actual: Double, _ expected: Double) -> Double {
        abs(actual - expected) / max(1, abs(expected))
    }
}

@Suite("PH01 Cartesian frames")
struct CartesianFrameTests {
    @Test("handedness is explicit and generic")
    func detectsHandedness() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let x = try UnitVector3D(x: 1, y: 0, z: 0)
        let y = try UnitVector3D(x: 0, y: 1, z: 0)
        let positiveZ = try UnitVector3D(x: 0, y: 0, z: 1)
        let negativeZ = try UnitVector3D(x: 0, y: 0, z: -1)
        let right = try CartesianFrame3D(origin: origin, xAxis: x, yAxis: y, zAxis: positiveZ)
        let left = try CartesianFrame3D(origin: origin, xAxis: x, yAxis: y, zAxis: negativeZ)
        #expect(right.handedness == .rightHanded)
        #expect(left.handedness == .leftHanded)

        let basis = [x, y, positiveZ]
        let permutations = [
            (0, 1, 2, FrameHandedness.rightHanded),
            (1, 2, 0, FrameHandedness.rightHanded),
            (2, 0, 1, FrameHandedness.rightHanded),
            (1, 0, 2, FrameHandedness.leftHanded),
            (0, 2, 1, FrameHandedness.leftHanded),
            (2, 1, 0, FrameHandedness.leftHanded),
        ]
        for permutation in permutations {
            let frame = try CartesianFrame3D(
                origin: origin,
                xAxis: basis[permutation.0],
                yAxis: basis[permutation.1],
                zAxis: basis[permutation.2]
            )
            #expect(frame.handedness == permutation.3)
        }
    }

    @Test("non-orthonormal or unexpectedly handed frames refuse")
    func rejectsNonOrthonormalAndUnexpectedHandedness() throws {
        let origin = try FinitePoint3D(x: 0, y: 0, z: 0)
        let x = try UnitVector3D(x: 1, y: 0, z: 0)
        let y = try UnitVector3D(x: 0, y: 1, z: 0)
        let positiveZ = try UnitVector3D(x: 0, y: 0, z: 1)
        let negativeZ = try UnitVector3D(x: 0, y: 0, z: -1)
        let diagonal = try UnitVector3D(
            x: 1 / 2.0.squareRoot(), y: 1 / 2.0.squareRoot(), z: 0)
        #expect(throws: SpatialContractError.nonOrthonormalFrame) {
            try CartesianFrame3D(origin: origin, xAxis: x, yAxis: diagonal, zAxis: positiveZ)
        }
        #expect(throws: SpatialContractError.unexpectedHandedness(
            expected: .rightHanded, actual: .leftHanded)) {
            try CartesianFrame3D(
                origin: origin, xAxis: x, yAxis: y, zAxis: negativeZ,
                requiring: .rightHanded)
        }
    }
}
