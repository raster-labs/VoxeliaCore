// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaGeometry

@Suite("PH03 refusal registries")
struct PH03RefusalRegistryTests {
    @Test("geometry registry is unique and exhaustive")
    func geometryRegistry() {
        let errors: [GeometryContractError] = [
            .nonPositiveRayLength(0),
            .distanceOutsideRay(distance: 2, length: 1),
            .invertedBounds(axis: .x),
            .emptyParallelRayBundle,
            .rayDirectionMismatch(index: 1),
        ]
        let identities = errors.map(GeometryRefusalRegistry.identity)
        #expect(identities == GeometryRefusalRegistry.all)
        #expect(Set(identities.map(\.code)).count == identities.count)
    }

    @Test("CPU registry is unique and exhaustive")
    func cpuRegistry() {
        let errors: [CPUContractError] = [
            .nonFiniteVoxelCoordinate,
            .componentOutOfBounds(index: 1, upperBound: 1),
            .componentInterpretationUnsupported,
            .worldToIndexUnavailable,
            .tooFewTransferControlPoints(observed: 1),
            .nonFiniteTransferControlPoint(index: 0),
            .transferChannelOutOfRange(index: 0),
            .transferScalarsNotStrictlyIncreasing(index: 1),
            .nonFiniteClassificationScalar,
            .nonPositiveMarchStep,
            .invalidMaximumSampleCount(0),
            .sampleBudgetExceeded(required: 2, maximum: 1),
            .invalidImageDimensions(columns: 0, rows: 1),
            .rayCountMismatch(expected: 1, actual: 0),
            .pixelCountMismatch(expected: 1, actual: 0),
            .invalidHeadlightPlan,
        ]
        let identities = errors.map(CPURefusalRegistry.identity)
        #expect(identities == CPURefusalRegistry.all)
        #expect(Set(identities.map(\.code)).count == identities.count)
    }
}
