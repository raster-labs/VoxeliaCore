// SPDX-License-Identifier: MIT

import Testing
import VoxeliaGeometry
import VoxeliaSpatial

@Suite("PH03 finite parallel geometry")
struct PH03GeometryTests {
    @Test("finite ray segments evaluate exact endpoints")
    func finiteRayEndpoints() throws {
        let ray = try FiniteRaySegment3D(
            start: FinitePoint3D(x: 1, y: -2, z: 3),
            direction: UnitVector3D(x: 0, y: 0, z: 1),
            length: 4
        )
        #expect(try ray.point(atDistance: 0) == FinitePoint3D(x: 1, y: -2, z: 3))
        #expect(try ray.point(atDistance: 4) == FinitePoint3D(x: 1, y: -2, z: 7))
        #expect(throws: GeometryContractError.distanceOutsideRay(distance: 4.1, length: 4)) {
            try ray.point(atDistance: 4.1)
        }
    }

    @Test("parallel bundles refuse empty and mismatched directions")
    func parallelBundleRefusals() throws {
        #expect(throws: GeometryContractError.emptyParallelRayBundle) {
            try ParallelRayBundle(rays: [])
        }
        let forward = try FiniteRaySegment3D(
            start: FinitePoint3D(x: 0, y: 0, z: 0),
            direction: UnitVector3D(x: 0, y: 0, z: 1),
            length: 1
        )
        let sideways = try FiniteRaySegment3D(
            start: FinitePoint3D(x: 1, y: 0, z: 0),
            direction: UnitVector3D(x: 1, y: 0, z: 0),
            length: 1
        )
        #expect(throws: GeometryContractError.rayDirectionMismatch(index: 1)) {
            try ParallelRayBundle(rays: [forward, sideways])
        }
        #expect(throws: GeometryContractError.nonPositiveRayLength(0)) {
            try FiniteRaySegment3D(
                start: FinitePoint3D(x: 0, y: 0, z: 0),
                direction: UnitVector3D(x: 0, y: 0, z: 1),
                length: 0
            )
        }
    }

    @Test("axis-aligned bounds include their closed faces")
    func closedBounds() throws {
        let bounds = try AxisAlignedBounds3D(
            minimum: FinitePoint3D(x: -0.5, y: -1, z: -2),
            maximum: FinitePoint3D(x: 3.5, y: 1, z: 2)
        )
        #expect(bounds.contains(try FinitePoint3D(x: -0.5, y: 0, z: 2)))
        #expect(!bounds.contains(try FinitePoint3D(x: -0.500_1, y: 0, z: 2)))
        #expect(throws: GeometryContractError.invertedBounds(axis: .x)) {
            try AxisAlignedBounds3D(
                minimum: FinitePoint3D(x: 1, y: 0, z: 0),
                maximum: FinitePoint3D(x: 0, y: 1, z: 1)
            )
        }
    }
}
