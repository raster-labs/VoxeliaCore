// SPDX-License-Identifier: MIT
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Public exact world voxel selection")
struct PublicWorldVoxelSelectionTests {
    @Test("source seeds preserve the side of a midpoint lost by rounded continuous coordinates")
    func roundedHintRegression() throws {
        let volume = try PH03Fixture.volume(dimensions: .init(x: 2, y: 1, z: 1), values: [0, 255],
            origin: .init(x: -1, y: 0, z: 0), spacing: .init(x: 3, y: 1, z: 1))
        let sampler = try ScalarVolumeSampler(volume: volume)
        let below = try FinitePoint3D(x: Double(0.5).nextDown, y: 0, z: 0)
        let continuous = try sampler.voxelIndex(ofWorldPoint: below)
        #expect(continuous.x == 0.5)
        #expect(sampler.nearestVoxelIndices(at: continuous).x == 1)
        #expect(sampler.nearestVoxelIndices(atWorldPoint: below).x == 0)
        for value in [Double(0.5).nextDown, 0.5, Double(0.5).nextUp] {
            let point = try FinitePoint3D(x: value, y: 0, z: 0)
            let selected = sampler.nearestVoxelIndices(atWorldPoint: point)
            #expect(selected.x == (value < 0.5 ? 0 : 1) && selected.y == 0 && selected.z == 0)
        }
    }

    @Test("closed support and increasing-index ties survive anisotropic rotated and reflected axes")
    func transformedBoundaries() throws {
        let source = try PH03Fixture.volume(dimensions: .init(x: 3, y: 3, z: 3), values: Array(0..<27))
        for sign in [-1.0, 1.0] {
            let geometry = try VoxelCenterGeometry(dimensions: source.layout.dimensions,
                origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 0, y: 1, z: 0),
                yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: sign),
                spacing: .init(x: 2, y: 4, z: 8))
            let volume = try NativeScalarVolume(storage: source.storage, layout: source.layout,
                byteOrder: source.byteOrder, significantBits: source.significantBits,
                calibration: source.calibration, polarity: source.polarity, geometry: geometry,
                sourceIdentity: source.sourceIdentity)
            let sampler = try ScalarVolumeSampler(volume: volume)
            // Exact integer world boundaries; expectations use their signed
            // ordering directly, never an inverse transform or sampler result.
            for axis in 0..<3 {
                let scale = [2.0, 4.0, 8.0][axis]
                for boundary in [-0.5, 0.5, 1.5, 2.5] {
                    let localBoundary = boundary * scale
                    for local in [localBoundary.nextDown, localBoundary, localBoundary.nextUp] {
                        let point: FinitePoint3D
                        if axis == 0 { point = try .init(x: 0, y: local, z: 0) }
                        else if axis == 1 { point = try .init(x: -local, y: 0, z: 0) }
                        else { point = try .init(x: 0, y: 0, z: sign * local) }
                        let expected: Int? = local < -0.5 * scale || local > 2.5 * scale ? nil
                            : (local < 0.5 * scale ? 0 : (local < 1.5 * scale ? 1 : 2))
                        let actual = sampler.nearestVoxelIndices(atWorldPoint: point)
                        let indices = [actual.x, actual.y, actual.z]
                        for component in 0..<3 { #expect(indices[component] == (component == axis ? expected : 0)) }
                        if let expected {
                            let flat = axis == 0 ? expected : (axis == 1 ? expected * 3 : expected * 9)
                            #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest,
                                values: .stored)?.value == Double(flat))
                        } else {
                            #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored) == nil)
                        }
                    }
                }
            }
        }
    }

    @Test("geometry remains available independently of excluded source values and is exactly repeatable")
    func geometryOnlyAndRepeats() throws {
        let source = try PH03Fixture.volume(dimensions: .init(x: 2, y: 1, z: 1), values: [0, 255],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 255))
        let sampler = try ScalarVolumeSampler(volume: source)
        let point = try FinitePoint3D(x: 0.5, y: -0.5, z: 0.5)
        let indices = sampler.nearestVoxelIndices(atWorldPoint: point)
        #expect(indices.x == 1 && indices.y == 0 && indices.z == 0)
        #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored) == nil)
        for _ in 0..<100 { #expect(sampler.nearestVoxelIndices(atWorldPoint: point) == indices) }
        let outside = sampler.nearestVoxelIndices(atWorldPoint: try .init(x: 2, y: 1, z: 0))
        #expect(outside.x == nil && outside.y == nil && outside.z == 0)
    }
}
