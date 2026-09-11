// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Bounded source ray profiles", .serialized)
struct ScalarRayProfileTests {
    @Test("ordered source samples retain endpoints, first extrema and descriptive moments")
    func orderedSamples() throws {
        let request = try request(values: [5, 20, 20, 5])
        let result = try execute(request)
        #expect(result.samples.map { $0?.value } == [5, 20, 20, 5])
        #expect(result.minimumIndex == 0 && result.maximumIndex == 1)
        #expect(result.statistics?.mean == 12.5 && result.statistics?.populationStandardDeviation == 7.5)
        #expect(result.statistics?.sampleCount == 4)
        #expect(result.includedCoverage == 4 && result.unavailableSampleCount == 0)
        #expect(try result.point(at: 0) == .init(x: 0, y: 0, z: 0))
        #expect(try result.point(at: 3) == .init(x: 0, y: 0, z: 3))
        #expect(result.sourceFieldIdentity == request.field.fieldIdentity)
        #expect(result.requestIdentity == request.contentIdentity)
        #expect(try request.field.volume.storage.byte(at: 1) == 20)
    }

    @Test("unavailable slots, exclusion and partial coverage cannot collapse or shift depth")
    func coverage() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [10, 20, 30],
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20))
        let request = try make(source: source, depth: .init(firstOffset: -1, lastOffset: 3, sampleCount: 9))
        let result = try execute(request)
        #expect(result.samples.map { $0?.value } == [nil, 10, 10, 10, nil, 30, 30, 30, nil])
        #expect(result.samples.map { $0?.coverage } == [nil, 1, 1, 0.5, nil, 0.5, 1, 1, nil])
        #expect(result.minimumIndex == 1 && result.maximumIndex == 5)
        #expect(result.unavailableSampleCount == 3 && result.partiallyCoveredSampleCount == 2)
        #expect(result.includedCoverage == 5 && result.statistics?.sampleCount == 6)
        #expect(try result.point(at: 5) == .init(x: 0, y: 0, z: 1.5))
        let empty = try execute(make(source: source, depth: .init(firstOffset: 4, lastOffset: 5, sampleCount: 3)))
        #expect(empty.samples == [nil, nil, nil] && empty.statistics == nil)
        #expect(empty.minimumIndex == nil && empty.maximumIndex == nil && empty.includedCoverage == 0)
    }

    @Test("profile descriptive mean stays separate from coverage-weighted projection")
    func projectionAgreement() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [10, 20, 30],
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20))
        let request = try make(source: source, depth: .init(firstOffset: 0.5, lastOffset: 2.5, sampleCount: 3))
        let result = try execute(request)
        #expect(result.samples.map { $0?.value } == [10, 30, 30])
        #expect(abs(try #require(result.statistics?.mean) - 70.0 / 3) < 1e-13)
        for (reduction, expected) in [(ScalarSampleReduction.maximum, 30.0), (.minimum, 10), (.mean, 25)] {
            let projected = try ScalarGridSampling.execute(.init(field: request.field, grid: request.grid,
                depth: request.depth, interpolation: request.interpolation, values: request.values, reduction: reduction),
                budget: budget())
            #expect(projected.samples[0]?.value == expected)
            #expect(projected.samples[0]?.coverage == result.includedCoverage / 3)
        }
    }

    @Test("negative calibration reverses extrema and an explicit pipeline applies only once")
    func valueDomains() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [10, 20, 30])
        let calibrated = try NativeScalarVolume(storage: source.storage, layout: source.layout,
            byteOrder: source.byteOrder, significantBits: source.significantBits,
            calibration: .init(slope: -2, intercept: 100), polarity: .lowValuesBright,
            geometry: source.geometry, sourceIdentity: source.sourceIdentity)
        let depth = try ScalarSamplingDepth(firstOffset: 0, lastOffset: 2, sampleCount: 3)
        let result = try execute(make(source: calibrated, depth: depth, values: .calibrated))
        #expect(result.samples.map { $0?.value } == [80, 60, 40])
        #expect(result.maximumIndex == 0 && result.minimumIndex == 2)
        let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: source.sourceIdentity),
            unit: nil, provenance: nil)
        let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .affine(.init(scale: 3, offset: 7)),
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20))
        let transformed = try execute(make(source: calibrated, depth: depth, values: .pipeline(pipeline)))
        #expect(transformed.samples.map { $0?.value } == [37, nil, 97])
        #expect(transformed.minimumIndex == 0 && transformed.maximumIndex == 2)
    }

    @Test("oblique ray, anisotropic grid and nonzero column/row use the actual world prescription")
    func obliqueRay() throws {
        var values: [UInt8] = []
        for z in 0..<3 {
            for y in 0..<3 {
                for x in 0..<3 { values.append(UInt8(x + 10 * y + 70 * z)) }
            }
        }
        let source = try PH03Fixture.volume(dimensions: (3, 3, 3), values: values)
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 1),
            xAxis: .init(x: -0.8, y: 0.6, z: 0), yAxis: .init(x: 0, y: 0, z: 1),
            zAxis: .init(x: 0.6, y: 0.8, z: 0))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 2, rows: 2, columnSpacing: 0.25, rowSpacing: 0.5)
        let request = try ScalarRayProfileRequest(field: .init(sourceVolume: source), grid: grid, column: 1, row: 1,
            depth: .init(firstOffset: 0.5, lastOffset: 1.5, sampleCount: 5), interpolation: .linear, values: .stored)
        let result = try execute(request)
        for index in 0..<5 {
            let offset = 0.5 + 0.25 * Double(index)
            let point = try result.point(at: index)
            #expect(abs(point.x - (-0.2 + 0.6 * offset)) < 1e-14)
            #expect(abs(point.y - (0.15 + 0.8 * offset)) < 1e-14 && point.z == 1.5)
            #expect(abs(try #require(result.samples[index]?.value) - (106.3 + 8.6 * offset)) < 1e-12)
        }
        #expect(result.minimumIndex == 0 && result.maximumIndex == 4)
    }

    @Test("nearest ray preserves exact world boundary side and reflected depth order")
    func nearestBoundaries() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 2), values: [11, 29])
        for (point, expected) in [(0.5.nextDown, 11.0), (0.5, 29), (0.5.nextUp, 29)] {
            let request = try make(source: source, depth: .init(firstOffset: point, lastOffset: point, sampleCount: 1),
                interpolation: .nearest)
            #expect(try execute(request).samples[0]?.value == expected)
        }
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 1),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: -1, z: 0), zAxis: .init(x: 0, y: 0, z: -1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
        let request = try ScalarRayProfileRequest(field: .init(sourceVolume: source), grid: grid, column: 0, row: 0,
            depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: 2), interpolation: .nearest, values: .stored)
        #expect(try execute(request).samples.map { $0?.value } == [29, 11])
        #expect(try execute(request).maximumIndex == 0)
    }

    @Test("payload/work ceilings and integer overflow refuse before allocation, including empty rays")
    func admission() throws {
        let request = try request(values: [1, 2])
        let bytes = 2 * MemoryLayout<ScalarSample?>.stride
        #expect(try ScalarRayProfile.preflight(request, budget: .init(maximumOutputBytes: bytes, maximumSampleCount: 2))
            .outputPayloadBytes == bytes)
        for (limit, count, field, required, maximum) in [
            (bytes - 1, 2, ScalarSamplingBudgetField.outputBytes, bytes, bytes - 1),
            (bytes, 1, .sampleCount, 2, 1),
        ] {
            #expect(throws: ImagingContractError.samplingBudgetExceeded(field: field, required: required, maximum: maximum)) {
                try ScalarRayProfile.execute(request, budget: .init(maximumOutputBytes: limit, maximumSampleCount: count))
            }
        }
        let enormous = try make(source: request.field.volume,
            depth: .init(firstOffset: 20, lastOffset: 21, sampleCount: Int.max))
        #expect(throws: ImagingContractError.samplingWorkOverflow) {
            try ScalarRayProfile.preflight(enormous, budget: .init(maximumOutputBytes: Int.max, maximumSampleCount: Int.max))
        }
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .x, index: 1, upperBound: 1)) {
            try ScalarRayProfileRequest(field: request.field, grid: request.grid, column: 1, row: 0,
                depth: request.depth, interpolation: .nearest, values: .stored)
        }
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .z, index: -1, upperBound: 2)) {
            try execute(request).point(at: -1)
        }
    }

    @Test("requests bind grid position, depth, interpolation and domain; budget does not change results")
    func identity() throws {
        let request = try request(values: [1, 2, 3])
        let baseline = try execute(request)
        for _ in 0..<100 { #expect(try execute(request) == baseline) }
        #expect(try ScalarRayProfile.execute(request, budget: .init(maximumOutputBytes: 10000, maximumSampleCount: 1000)) == baseline)
        let nearest = try make(source: request.field.volume, depth: request.depth, interpolation: .nearest)
        let calibrated = try make(source: request.field.volume, depth: request.depth, values: .calibrated)
        let thinner = try make(source: request.field.volume, depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: 3))
        let grid = try ScalarSamplingGrid(frame: request.grid.frame, columns: 2, rows: 2, columnSpacing: 1, rowSpacing: 1)
        var identities = Set([request.contentIdentity, nearest.contentIdentity, calibrated.contentIdentity, thinner.contentIdentity])
        for (column, row) in [(0, 0), (0, 1), (1, 0)] {
            let changed = try ScalarRayProfileRequest(field: request.field, grid: grid, column: column, row: row,
                depth: request.depth, interpolation: .linear, values: .stored)
            identities.insert(changed.contentIdentity)
        }
        #expect(identities.count == 7)
    }

    @Test("cancelled analysis cannot publish a partial profile")
    func cancellation() async throws {
        let request = try request(values: [1, 2, 3])
        let gate = RayProfileStartGate()
        let task = Task {
            await gate.wait()
            return try ScalarRayProfile.execute(request, budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 100))
        }
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func request(values: [UInt8]) throws -> ScalarRayProfileRequest {
        try make(source: PH03Fixture.volume(dimensions: (1, 1, values.count), values: values),
            depth: .init(firstOffset: 0, lastOffset: Double(values.count - 1), sampleCount: values.count))
    }
    private func make(source: NativeScalarVolume, depth: ScalarSamplingDepth,
                      interpolation: ScalarInterpolation = .linear, values: ScalarSamplingValues = .stored) throws
        -> ScalarRayProfileRequest {
        let grid = try ScalarSamplingGrid(frame: .init(origin: .init(x: 0, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
            columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1)
        return try .init(field: .init(sourceVolume: source), grid: grid, column: 0, row: 0,
            depth: depth, interpolation: interpolation, values: values)
    }
    private func budget() throws -> ScalarGridSamplingBudget {
        try .init(maximumOutputBytes: 4096, maximumSampleCount: 100)
    }
    private func execute(_ request: ScalarRayProfileRequest) throws -> ScalarRayProfileResult {
        try ScalarRayProfile.execute(request, budget: budget())
    }
}

private actor RayProfileStartGate {
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if ready { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() { ready = true; waiter?.resume(); waiter = nil }
}
