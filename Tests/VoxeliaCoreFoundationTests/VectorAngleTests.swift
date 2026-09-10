// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaSpatial

@Suite("Generic vector angles")
struct VectorAngleTests {
    @Test("analytic parallel, perpendicular and opposite directions")
    func analyticDirections() throws {
        let first = try FiniteVector3D(x: 1, y: 2, z: 3)
        let perpendicular = try FiniteVector3D(x: -2, y: 1, z: 0)
        #expect(try first.angleRadians(to: first) == 0)
        #expect(try abs(first.angleRadians(to: perpendicular) - .pi / 2) < 1e-14)
        #expect(try first.angleRadians(to: first.scaled(by: -1)) == .pi)
        #expect(try first.angleRadians(to: perpendicular) == perpendicular.angleRadians(to: first))
    }

    @Test("scale extremes and near-collinear directions retain angular resolution")
    func scalingAndConditioning() throws {
        let x = try FiniteVector3D(x: 1, y: 0, z: 0)
        for scale in [1e-300, 1.0, 1e300] {
            let diagonal = try FiniteVector3D(x: scale, y: scale, z: 0)
            #expect(try abs(x.angleRadians(to: diagonal) - .pi / 4) < 1e-14)
        }
        let near = try FiniteVector3D(x: 1, y: 1e-12, z: 0)
        #expect(try abs(x.angleRadians(to: near) - 1e-12) < 1e-25)
        let opposite = try FiniteVector3D(x: -1, y: 1e-12, z: 0)
        #expect(try abs(x.angleRadians(to: opposite) - (.pi - 1e-12)) < 1e-15)
        let subnormal = try FiniteVector3D(x: 1, y: 1e-320, z: 0)
        #expect(try x.angleRadians(to: subnormal) > 0)
    }

    @Test("either zero-length direction refuses rather than inventing an angle")
    func zeroDirections() throws {
        let zero = try FiniteVector3D(x: 0, y: 0, z: 0)
        let axis = try FiniteVector3D(x: 0, y: 0, z: 1)
        #expect(throws: SpatialContractError.zeroLengthVector) { try zero.angleRadians(to: axis) }
        #expect(throws: SpatialContractError.zeroLengthVector) { try axis.angleRadians(to: zero) }
        #expect(throws: SpatialContractError.zeroLengthVector) { try zero.angleRadians(to: zero) }
    }
}
