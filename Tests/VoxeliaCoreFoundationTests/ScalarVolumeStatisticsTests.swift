// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaStorage

@testable import VoxeliaImaging

@Suite("Bounded scalar population statistics", .serialized)
struct ScalarVolumeStatisticsTests {
    @Test("all small-grid masks agree with independent integer moments")
    func exhaustiveMasks() throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: Array(0...7))
        let field = try ScalarImageField(sourceVolume: volume)
        for bits in UInt16(0)...255 {
            let selected = try mask(UInt8(bits), volume: volume)
            let request = try ScalarVolumeStatisticsRequest(field: field, values: .stored, mask: selected)
            let result = try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 8))
            let values = (0..<8).filter { bits & (1 << $0) != 0 }.map(Double.init)
            #expect(result.requestIdentity == request.contentIdentity)
            #expect(result.selectedVoxelCount == values.count && result.excludedVoxelCount == 0)
            #expect(result.footprint.visitedVoxelCount == 8 && result.footprint.additionalSamplePayloadBytes == 0)
            if values.isEmpty { #expect(result.statistics == nil); continue }
            let stats = try #require(result.statistics)
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + $1 * $1 } / Double(values.count) - mean * mean
            #expect(stats.sampleCount == values.count && stats.minimum == values.min() && stats.maximum == values.max())
            #expect(abs(stats.mean - mean) < 1e-13)
            #expect(abs(stats.populationStandardDeviation - variance.squareRoot()) < 1e-13)
        }
        #expect(try volume.storage.byte(at: 7) == 7)
    }

    @Test("calibration and source exclusion precede statistics, independently of mask selection")
    func calibratedExclusion() throws {
        let raw = try PH03Fixture.volume(dimensions: (4, 1, 1), values: [0, 1, 2, 3],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let volume = try NativeScalarVolume(storage: raw.storage, layout: raw.layout, byteOrder: raw.byteOrder,
            significantBits: raw.significantBits, calibration: .init(slope: -10, intercept: 30),
            polarity: .lowValuesBright, geometry: raw.geometry, sourceIdentity: raw.sourceIdentity,
            storedValueExclusion: raw.storedValueExclusion)
        let field = try ScalarImageField(sourceVolume: volume)
        let request = try ScalarVolumeStatisticsRequest(field: field, values: .calibrated)
        let result = try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 4))
        let stats = try #require(result.statistics)
        #expect(result.selectedVoxelCount == 4 && result.excludedVoxelCount == 1)
        #expect(stats.sampleCount == 3 && stats.minimum == 0 && stats.maximum == 20 && stats.mean == 10)
        #expect(abs(stats.populationStandardDeviation - (200.0 / 3).squareRoot()) < 1e-13)
        for (bits, selected) in [(UInt8(0), 0), (UInt8(1), 1)] {
            let empty = try ScalarVolumeStatistics.execute(.init(field: field,
                values: .calibrated, mask: mask(bits, volume: volume)), budget: .init(maximumVoxelCount: 4))
            #expect(empty.statistics == nil && empty.selectedVoxelCount == selected && empty.excludedVoxelCount == selected)
        }
        let stored = try ScalarVolumeStatistics.execute(.init(field: field, values: .stored),
            budget: .init(maximumVoxelCount: 4))
        #expect(stored.statistics?.mean == 2 && stored.requestIdentity != request.contentIdentity)
    }

    @Test("explicit pipeline is applied once and its exclusion is additional to the volume exclusion")
    func explicitPipeline() throws {
        let volume = try PH03Fixture.volume(dimensions: (4, 1, 1), values: [0, 1, 2, 3],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: volume.sourceIdentity),
            unit: nil, provenance: nil)
        let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .affine(.init(scale: -2, offset: 10)),
            storedValueExclusion: .init(inclusiveLowerBound: 1, upperBound: 1))
        let request = try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), values: .pipeline(pipeline))
        let result = try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 4))
        #expect(result.selectedVoxelCount == 4 && result.excludedVoxelCount == 2)
        #expect(result.statistics?.minimum == 4 && result.statistics?.maximum == 6)
        #expect(result.statistics?.mean == 5 && result.statistics?.populationStandardDeviation == 1)
    }

    @Test("centred statistics preserve small spread at a large offset and large finite spread")
    func numericalRange() throws {
        let offset = try statistics([1e12 - 1, 1e12, 1e12 + 1])
        #expect(offset.mean == 1e12)
        #expect(abs(offset.populationStandardDeviation - (2.0 / 3).squareRoot()) < 1e-15)
        for amplitude in [1e-150, 1e150, 1e308, Double.greatestFiniteMagnitude] {
            let symmetric = try statistics([-amplitude, amplitude])
            #expect(symmetric.mean == 0)
            #expect(abs(symmetric.populationStandardDeviation / amplitude - 1) < 1e-15)
            let constant = try statistics([amplitude, amplitude, amplitude])
            #expect(constant.mean == amplitude && constant.populationStandardDeviation == 0)
        }
        let singleton = try statistics([-0.0])
        #expect(singleton.mean.bitPattern == 0 && singleton.populationStandardDeviation.bitPattern == 0)
    }

    @Test("budget, geometry and component refusals precede scanning")
    func admission() throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 2])
        let request = try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), values: .stored)
        #expect(throws: ScalarVolumeStatisticsError.invalidBudget) { try ScalarVolumeStatisticsBudget(maximumVoxelCount: -1) }
        #expect(throws: ScalarVolumeStatisticsError.budgetExceeded) {
            try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 1))
        }
        let foreign = try PH03Fixture.volume(dimensions: .init(x: 2, y: 1, z: 1), values: [1, 2],
            origin: .init(x: 1, y: 0, z: 0), spacing: .init(x: 1, y: 1, z: 1))
        #expect(throws: ScalarVolumeStatisticsError.maskGeometryMismatch) {
            try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), values: .stored,
                mask: mask(3, volume: foreign))
        }
        #expect(throws: (any Error).self) {
            try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), component: 1, values: .stored)
        }
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(throws: ScalarVolumeStatisticsError.nonFiniteArithmetic) { try statistics([value]) }
        }
        #expect(Set(ScalarVolumeStatisticsRefusalRegistry.all.map(\.code)).count == 4)
    }

    @Test("successful work budgets do not affect deterministic results or request identity")
    func determinism() throws {
        let volume = try PH03Fixture.volume(dimensions: (8, 1, 1), values: [0, 20, 5, 250, 40, 10, 15, 127])
        let request = try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), values: .calibrated)
        let result = try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 8))
        for _ in 0..<100 {
            #expect(try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 100)) == result)
        }
    }

    @Test("cancelled work returns no partial statistics")
    func cancellation() async throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 2])
        let request = try ScalarVolumeStatisticsRequest(field: .init(sourceVolume: volume), values: .stored)
        let gate = StatisticsStartGate()
        let task = Task {
            await gate.wait()
            return try ScalarVolumeStatistics.execute(request, budget: .init(maximumVoxelCount: 2))
        }
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func statistics(_ values: [Double]) throws -> ScalarSampleStatistics {
        var accumulator = ScalarStatisticsAccumulator()
        for value in values { try accumulator.append(value) }
        return try #require(try accumulator.result())
    }

    private func mask(_ bits: UInt8, volume: NativeScalarVolume) throws -> BinaryVoxelMask {
        try .init(packedBits: .init(copying: [bits], budget: .init(maximumBytes: 1)),
            geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
    }
}

private actor StatisticsStartGate {
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if ready { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() { ready = true; waiter?.resume(); waiter = nil }
}
