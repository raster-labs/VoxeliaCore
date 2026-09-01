// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCPU
import VoxeliaGeometry
import VoxeliaImaging

@Suite("PH03 deterministic CPU reference renderer")
struct PH03ReferenceRendererTests {
    @Test("constant slab matches the closed-form emission-absorption result")
    func constantSlab() throws {
        let volume = try PH03Fixture.volume(
            dimensions: (1, 1, 4), values: [1, 1, 1, 1]
        )
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 0.8, 0.4, 0.2, 0.25)
        )
        let pixel = try ReferenceVolumeRenderer.integrate(
            volume: volume,
            ray: PH03Fixture.ray(x: 0, y: 0, length: 4),
            transferFunction: transfer,
            plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        )
        let opacity = 1 - 0.75 * 0.75 * 0.75 * 0.75
        #expect(abs(pixel.opacity - opacity) < 1e-15)
        #expect(abs(pixel.red - 0.8 * opacity) < 1e-15)
        #expect(abs(pixel.green - 0.4 * opacity) < 1e-15)
        #expect(abs(pixel.blue - 0.2 * opacity) < 1e-15)
    }

    @Test("linear ramp sampling uses exact voxel centres")
    func rampRay() throws {
        let volume = try PH03Fixture.volume(
            dimensions: (1, 1, 2), values: [0, 100]
        )
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (100, 1, 1, 1, 1)
        )
        let pixel = try ReferenceVolumeRenderer.integrate(
            volume: volume,
            ray: PH03Fixture.ray(x: 0, y: 0, length: 2),
            transferFunction: transfer,
            plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        )
        #expect(pixel.red == 1)
        #expect(pixel.green == 1)
        #expect(pixel.blue == 1)
        #expect(pixel.opacity == 1)
    }

    @Test("synthetic sphere distinguishes central and corner rays")
    func sphereFixture() throws {
        var values = [UInt8]()
        for z in 0..<5 {
            for y in 0..<5 {
                for x in 0..<5 {
                    let squared = (x - 2) * (x - 2) + (y - 2) * (y - 2) + (z - 2) * (z - 2)
                    values.append(squared <= 3 ? 1 : 0)
                }
            }
        }
        let volume = try PH03Fixture.volume(dimensions: (5, 5, 5), values: values)
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 1, 1, 1, 0.5)
        )
        let plan = try ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        let central = try ReferenceVolumeRenderer.integrate(
            volume: volume,
            ray: PH03Fixture.ray(x: 2, y: 2, length: 5),
            transferFunction: transfer,
            plan: plan
        )
        let corner = try ReferenceVolumeRenderer.integrate(
            volume: volume,
            ray: PH03Fixture.ray(x: 0, y: 0, length: 5),
            transferFunction: transfer,
            plan: plan
        )
        #expect(central.opacity == 0.875)
        #expect(corner == .transparent)
    }

    @Test("orientation witness has a locked row-major golden")
    func orientationWitnessGolden() throws {
        let values: [UInt8] = [0, 1, 2, 10, 11, 12]
        let volume = try PH03Fixture.volume(dimensions: (3, 2, 1), values: values)
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 1),
            high: (12, 1, 0.5, 0.25, 1)
        )
        let rays = try ParallelRayBundle(rays: [
            PH03Fixture.ray(x: 0, y: 0, length: 1),
            PH03Fixture.ray(x: 1, y: 0, length: 1),
            PH03Fixture.ray(x: 2, y: 0, length: 1),
            PH03Fixture.ray(x: 0, y: 1, length: 1),
            PH03Fixture.ray(x: 1, y: 1, length: 1),
            PH03Fixture.ray(x: 2, y: 1, length: 1),
        ])
        let plan = try ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        let first = try ReferenceVolumeRenderer.render(
            volume: volume,
            rays: rays,
            columns: 3,
            rows: 2,
            transferFunction: transfer,
            plan: plan
        )
        let repeated = try ReferenceVolumeRenderer.render(
            volume: volume,
            rays: rays,
            columns: 3,
            rows: 2,
            transferFunction: transfer,
            plan: plan
        )
        #expect(first.contentIdentity == repeated.contentIdentity)
        #expect(
            first.contentIdentity.hex
                == "5953c18610292e52d5b8d326c7861f05a01450ea8de53a712d7c7a8dc4ae0fb0"
        )
        #expect(first.rgba8.count == 24)
        #expect(first.pixel(column: 0, row: 0)?.red == 0)
        #expect(first.pixel(column: 2, row: 1)?.red == 1)
    }

    @Test("ray and image work are bounded and mismatches refuse")
    func boundedWorkRefusals() throws {
        let ray = try PH03Fixture.ray(x: 0, y: 0, length: 5)
        let plan = try ReferenceMarchPlan(
            stepLength: 1,
            referenceLength: 1,
            maximumSampleCount: 4
        )
        #expect(throws: CPUContractError.sampleBudgetExceeded(required: 5, maximum: 4)) {
            try plan.sampleCount(for: ray)
        }
        let bundle = try ParallelRayBundle(rays: [ray])
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 5), values: [0, 0, 0, 0, 0])
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 1, 1, 1, 1)
        )
        #expect(throws: CPUContractError.rayCountMismatch(expected: 2, actual: 1)) {
            try ReferenceVolumeRenderer.render(
                volume: volume,
                rays: bundle,
                columns: 2,
                rows: 1,
                transferFunction: transfer,
                plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
            )
        }
    }

    @Test("the final partial step contributes its exact physical length")
    func finalPartialStep() throws {
        let volume = try PH03Fixture.volume(
            dimensions: (1, 1, 3), values: [1, 1, 1]
        )
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 1, 1, 1, 0.2)
        )
        let pixel = try ReferenceVolumeRenderer.integrate(
            volume: volume,
            ray: PH03Fixture.ray(x: 0, y: 0, length: 2.5),
            transferFunction: transfer,
            plan: ReferenceMarchPlan(stepLength: 1, referenceLength: 1)
        )
        let expected = 1 - pow(0.8, 2.5)
        #expect(abs(pixel.opacity - expected) < 1e-15)
    }

    @Test("excluded samples are transparent and partial coverage scales opacity")
    func storedValueExclusionCoverage() throws {
        let exclusion = try ScalarStoredValueExclusion(
            inclusiveLowerBound: 255,
            upperBound: 255
        )
        let transfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 1, 1, 1, 0.75)
        )
        let plan = try ReferenceMarchPlan(stepLength: 1, referenceLength: 1)

        let allExcluded = try ReferenceVolumeRenderer.integrate(
            volume: PH03Fixture.volume(
                dimensions: (1, 1, 2),
                values: [255, 255],
                storedValueExclusion: exclusion
            ),
            ray: PH03Fixture.ray(x: 0, y: 0, length: 2),
            transferFunction: transfer,
            plan: plan
        )
        #expect(allExcluded == .transparent)

        let halfCovered = try ReferenceVolumeRenderer.integrate(
            volume: PH03Fixture.volume(
                dimensions: (2, 1, 1),
                values: [1, 255],
                storedValueExclusion: exclusion
            ),
            ray: PH03Fixture.ray(x: 0.5, y: 0, length: 1),
            transferFunction: transfer,
            plan: plan
        )
        #expect(abs(halfCovered.opacity - 0.375) < 1e-15)
        #expect(abs(halfCovered.red - 0.375) < 1e-15)

        let opaqueTransfer = try PH03Fixture.transfer(
            low: (0, 0, 0, 0, 0),
            high: (1, 1, 1, 1, 1)
        )
        let halfCoveredOpaque = try ReferenceVolumeRenderer.integrate(
            volume: PH03Fixture.volume(
                dimensions: (2, 1, 1),
                values: [1, 255],
                storedValueExclusion: exclusion
            ),
            ray: PH03Fixture.ray(x: 0.5, y: 0, length: 1),
            transferFunction: opaqueTransfer,
            plan: plan
        )
        #expect(abs(halfCoveredOpaque.opacity - 0.5) < 1e-15)
        #expect(abs(halfCoveredOpaque.red - 0.5) < 1e-15)
    }

    @Test("reference images validate dimensions and pixel count transactionally")
    func imageValidation() {
        #expect(throws: CPUContractError.invalidImageDimensions(columns: 0, rows: 1)) {
            try ReferenceImage(columns: 0, rows: 1, pixels: [])
        }
        #expect(throws: CPUContractError.pixelCountMismatch(expected: 2, actual: 1)) {
            try ReferenceImage(
                columns: 2,
                rows: 1,
                pixels: [.transparent]
            )
        }
    }
}
