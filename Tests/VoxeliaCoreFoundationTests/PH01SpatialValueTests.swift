// SPDX-License-Identifier: MIT

import Testing
import VoxeliaSpatial

@Suite("PH01 finite spatial values")
struct FiniteSpatialValueTests {
    @Test("points and vectors canonicalize signed zero and reject non-finite input")
    func finiteValues() throws {
        let point = try FinitePoint3D(x: -0.0, y: 2, z: -3)
        #expect(point.x.bitPattern == 0)
        #expect(throws: SpatialContractError.nonFiniteValue(field: .pointX)) {
            try FinitePoint3D(x: .nan, y: 0, z: 0)
        }
        #expect(throws: SpatialContractError.nonFiniteValue(field: .vectorZ)) {
            try FiniteVector3D(x: 0, y: 0, z: .infinity)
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
    }

    @Test("validated inverse composes to identity within the published residual bound")
    func inverseRoundTripResidual() throws {
        let transform = try AffineTransform3D(rowMajor: [
            0, -2, 0, 15,
            3, 0, 0, -8,
            0, 0, 1.25, 4,
            0, 0, 0, 1,
        ])
        let product = try transform.concatenating(transform.inverted())
        for row in 0..<4 {
            for column in 0..<4 {
                let expected = row == column ? 1.0 : 0.0
                #expect(abs(try #require(product.element(row: row, column: column)) - expected) < 1e-12)
            }
        }
    }
}

@Suite("PH01 Cartesian frames")
struct CartesianFrameTests {
    private let origin = try! FinitePoint3D(x: 0, y: 0, z: 0)
    private let x = try! UnitVector3D(x: 1, y: 0, z: 0)
    private let y = try! UnitVector3D(x: 0, y: 1, z: 0)
    private let positiveZ = try! UnitVector3D(x: 0, y: 0, z: 1)
    private let negativeZ = try! UnitVector3D(x: 0, y: 0, z: -1)

    @Test("handedness is explicit and generic")
    func detectsHandedness() throws {
        let right = try CartesianFrame3D(origin: origin, xAxis: x, yAxis: y, zAxis: positiveZ)
        let left = try CartesianFrame3D(origin: origin, xAxis: x, yAxis: y, zAxis: negativeZ)
        #expect(right.handedness == .rightHanded)
        #expect(left.handedness == .leftHanded)
    }

    @Test("non-orthonormal or unexpectedly handed frames refuse")
    func rejectsNonOrthonormalAndUnexpectedHandedness() throws {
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
