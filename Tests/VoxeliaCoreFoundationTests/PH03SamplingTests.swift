// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaImaging
import VoxeliaSpatial

@Suite("PH03 trilinear sampling")
struct PH03SamplingTests {
    @Test("eight-corner ramp has an exact half-voxel mean")
    func halfVoxelRamp() throws {
        let volume = try PH03Fixture.volume(
            dimensions: (2, 2, 2),
            values: [0, 2, 4, 6, 8, 10, 12, 14]
        )
        let sampler = try TrilinearVolumeSampler(volume: volume)
        let middle = try sampler.storedValue(
            at: ContinuousVoxelIndex3D(x: 0.5, y: 0.5, z: 0.5)
        )
        #expect(middle == 7)
        let quarter = try sampler.storedValue(
            at: ContinuousVoxelIndex3D(x: 0.25, y: 0.5, z: 0.75)
        )
        #expect(quarter == 8.5)
    }

    @Test("physical half-voxel faces extend the nearest edge centre only")
    func physicalBoundaryPolicy() throws {
        let sampler = try TrilinearVolumeSampler(
            volume: PH03Fixture.volume(dimensions: (2, 1, 1), values: [10, 30])
        )
        #expect(try sampler.storedValue(at: .init(x: -0.5, y: -0.5, z: -0.5)) == 10)
        #expect(try sampler.storedValue(at: .init(x: 1.5, y: 0.5, z: 0.5)) == 30)
        #expect(try sampler.storedValue(at: .init(x: -0.500_1, y: 0, z: 0)) == nil)
        #expect(try sampler.storedValue(at: .init(x: 1.500_1, y: 0, z: 0)) == nil)
        #expect(try sampler.storedValue(at: .init(x: 0.5, y: 0, z: 0)) == 20)
    }

    @Test("world sampling inverts anisotropic translated geometry")
    func worldToIndex() throws {
        let dimensions = try VolumeDimensions(x: 2, y: 2, z: 1)
        let volume = try PH03Fixture.volume(
            dimensions: dimensions,
            values: [0, 10, 20, 30],
            origin: FinitePoint3D(x: 10, y: -5, z: 7),
            spacing: VoxelSpacing3D(x: 2, y: 4, z: 3)
        )
        let sampler = try TrilinearVolumeSampler(volume: volume)
        let value = try sampler.storedValue(
            atWorldPoint: FinitePoint3D(x: 11, y: -3, z: 7)
        )
        #expect(value == 15)
    }

    @Test("non-finite coordinates and non-scalar components refuse")
    func samplingRefusals() throws {
        #expect(throws: CPUContractError.nonFiniteVoxelCoordinate) {
            try ContinuousVoxelIndex3D(x: .nan, y: 0, z: 0)
        }
        let volume = try PH03Fixture.volume(
            dimensions: (1, 1, 1),
            values: [7],
            interpretation: .label
        )
        #expect(throws: CPUContractError.componentInterpretationUnsupported) {
            try TrilinearVolumeSampler(volume: volume)
        }
    }

    @Test("stored-value exclusion is coverage-aware and ignores zero-weight padding")
    func storedValueExclusionCoverage() throws {
        let exclusion = try ScalarStoredValueExclusion(
            inclusiveLowerBound: 250,
            upperBound: 255
        )
        let sampler = try TrilinearVolumeSampler(
            volume: PH03Fixture.volume(
                dimensions: (2, 1, 1),
                values: [10, 255],
                storedValueExclusion: exclusion
            )
        )

        let exactIncluded = try #require(
            try sampler.storedSample(at: .init(x: 0, y: 0, z: 0))
        )
        #expect(exactIncluded.value == 10)
        #expect(exactIncluded.coverage == 1)

        let boundary = try #require(
            try sampler.storedSample(at: .init(x: 0.5, y: 0, z: 0))
        )
        #expect(boundary.value == 10)
        #expect(boundary.coverage == 0.5)
        #expect(try sampler.storedSample(at: .init(x: 1, y: 0, z: 0)) == nil)
    }

    @Test("a wholly excluded trilinear footprint returns no scalar")
    func whollyExcludedFootprint() throws {
        let sampler = try TrilinearVolumeSampler(
            volume: PH03Fixture.volume(
                dimensions: (2, 2, 2),
                values: Array(repeating: 7, count: 8),
                storedValueExclusion: ScalarStoredValueExclusion(
                    inclusiveLowerBound: 7,
                    upperBound: 7
                )
            )
        )
        #expect(
            try sampler.calibratedSample(atWorldPoint: .init(x: 0.5, y: 0.5, z: 0.5))
                == nil
        )
    }
}
