// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Explicit plane and depth-grid numerical sampling")
struct ScalarGridSamplingTests {
    @Test("an exact source plane preserves stored samples and immutable source authority")
    func sourcePlane() throws {
        let volume = try PH03Fixture.volume(dimensions: (3, 3, 3), values: ramp())
        let field = try ScalarImageField(sourceVolume: volume)
        let grid = try ScalarSamplingGrid(frame: frame(origin: .init(x: 0, y: 0, z: 1)),
            columns: 3, rows: 3, columnSpacing: 1, rowSpacing: 1)
        let request = try ScalarGridSamplingRequest(field: field, grid: grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .linear,
            values: .stored, reduction: .mean)
        let result = try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 216, maximumSampleCount: 9))
        for y in 0..<3 {
            for x in 0..<3 {
                let sample = try #require(result.samples[x + 3*y])
                #expect(sample.value == Double(100 + 10*y + x) && sample.coverage == 1)
            }
        }
        #expect(result.sourceFieldIdentity == field.fieldIdentity)
        #expect(try field.requireSourceVolume() == volume)
        #expect(result.outputPayloadBytes == 9 * MemoryLayout<ScalarSample?>.stride)
        #expect(result.requestIdentity == request.contentIdentity)
        let repeated = try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 9))
        #expect(repeated.contentIdentity == result.contentIdentity)
    }

    @Test("oblique plane follows world coordinates without half-pixel shifts")
    func obliquePlane() throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (3, 3, 3), values: ramp()))
        let basis = try CartesianFrame3D(origin: .init(x: 1, y: 0, z: 1),
            xAxis: .init(x: 0.6, y: 0.8, z: 0), yAxis: .init(x: -0.8, y: 0.6, z: 0),
            zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: basis, columns: 3, rows: 2, columnSpacing: 0.25, rowSpacing: 0.25)
        let request = try ScalarGridSamplingRequest(field: field, grid: grid,
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .linear,
            values: .stored, reduction: .mean)
        let result = try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 6))
        for row in 0..<2 {
            for column in 0..<3 {
                let x = 1 + 0.15*Double(column) - 0.2*Double(row)
                let y = 0.2*Double(column) + 0.15*Double(row)
                let sample = try #require(result.samples[column + 3*row])
                #expect(abs(sample.value - (100 + x + 10*y)) < 1e-12)
            }
        }
    }

    @Test("maximum and minimum reduce in the requested calibrated domain")
    func negativeCalibration() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [10, 20, 30])
        let volume = try NativeScalarVolume(storage: source.storage, layout: source.layout,
            byteOrder: source.byteOrder, significantBits: source.significantBits,
            calibration: .init(slope: -2, intercept: 100), polarity: .lowValuesBright,
            geometry: source.geometry, sourceIdentity: source.sourceIdentity)
        let field = try ScalarImageField(sourceVolume: volume)
        var identities = Set<String>()
        for (mode, expected) in [(ScalarSampleReduction.maximum, 80.0), (.minimum, 40), (.mean, 60)] {
            let request = try request(field, first: -1, last: 1, count: 3, values: .calibrated, reduction: mode)
            let result = try execute(request)
            let sample = try #require(result.samples[0])
            #expect(abs(sample.value - expected) < 1e-12 && sample.coverage == 1)
            identities.insert(result.requestIdentity.hex)
        }
        #expect(identities.count == 3)
        // Reducing stored values then calibrating the maximum would give 40.
        let storedMaximum = try execute(request(field, first: -1, last: 1, count: 3, values: .stored, reduction: .maximum))
        #expect(storedMaximum.samples[0]?.value == 30)
    }

    @Test("coverage includes missing depth samples and mean weights partial footprints")
    func depthCoverage() throws {
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [10, 20, 30],
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20))
        let field = try ScalarImageField(sourceVolume: volume)
        // World z centres -1, 0, 1, 2, 3: two included, one excluded, two outside.
        let result = try execute(request(field, first: -2, last: 2, count: 5))
        let sample = try #require(result.samples[0])
        #expect(sample.value == 20 && sample.coverage == 0.4)
        // At z 0.5/1.5/2.5, footprints have coverage 0.5/0.5/1.
        let partial = try execute(request(field, first: -0.5, last: 1.5, count: 3))
        let partialSample = try #require(partial.samples[0])
        #expect(partialSample.value == 25 && partialSample.coverage == 2.0/3.0)
        let absent = try execute(request(field, first: 3, last: 5, count: 3))
        #expect(absent.samples == [nil])
    }

    @Test("invalid grids, depth and payload/work ceilings refuse before execution")
    func admission() throws {
        let basis = try frame(origin: .init(x: 0, y: 0, z: 0))
        #expect(throws: ImagingContractError.invalidSamplingGrid) {
            try ScalarSamplingGrid(frame: basis, columns: 2, rows: 2, columnSpacing: .nan, rowSpacing: 1)
        }
        #expect(throws: ImagingContractError.samplingWorkOverflow) {
            try ScalarSamplingGrid(frame: basis, columns: Int.max, rows: 2, columnSpacing: 1, rowSpacing: 1)
        }
        for (first, last, count) in [(0.0, 1.0, 1), (0, 0, 2), (1, 0, 2), (0, 1, 0), (-Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude, 2)] {
            #expect(throws: ImagingContractError.invalidSamplingDepth) {
                try ScalarSamplingDepth(firstOffset: first, lastOffset: last, sampleCount: count)
            }
        }
        #expect(throws: ImagingContractError.invalidSamplingBudget) {
            try ScalarGridSamplingBudget(maximumOutputBytes: -1, maximumSampleCount: 10)
        }
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [9]))
        let request = try request(field, first: 0, last: 1, count: 2)
        #expect(throws: ImagingContractError.samplingBudgetExceeded(field: .outputBytes,
            required: MemoryLayout<ScalarSample?>.stride, maximum: 0)) {
            try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 0, maximumSampleCount: 2))
        }
        #expect(throws: ImagingContractError.samplingBudgetExceeded(field: .sampleCount, required: 2, maximum: 1)) {
            try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 1))
        }
        let huge = try ScalarSamplingGrid(frame: basis, columns: Int.max, rows: 1, columnSpacing: 1, rowSpacing: 1)
        let oversized = try ScalarGridSamplingRequest(field: field, grid: huge, depth: request.depth,
            interpolation: .linear, values: .stored, reduction: .mean)
        #expect(throws: ImagingContractError.samplingWorkOverflow) {
            try execute(oversized)
        }
    }

    @Test("cancelled execution produces no output")
    func cancellation() async throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [9]))
        let request = try request(field, first: 0, last: 0, count: 1)
        let cancelled = await Task {
            unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
            do {
                _ = try execute(request)
                return false
            } catch is CancellationError {
                return true
            } catch { return false }
        }.value
        #expect(cancelled)
    }

    private func frame(origin: FinitePoint3D) throws -> CartesianFrame3D {
        try CartesianFrame3D(origin: origin, xAxis: .init(x: 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    }

    private func request(_ field: ScalarImageField, first: Double, last: Double, count: Int,
                         values: ScalarSamplingValues = .stored,
                         reduction: ScalarSampleReduction = .mean) throws -> ScalarGridSamplingRequest {
        try ScalarGridSamplingRequest(field: field,
            grid: .init(frame: frame(origin: .init(x: 0, y: 0, z: 1)), columns: 1, rows: 1, columnSpacing: 1, rowSpacing: 1),
            depth: .init(firstOffset: first, lastOffset: last, sampleCount: count),
            interpolation: .linear, values: values, reduction: reduction)
    }

    private func execute(_ request: ScalarGridSamplingRequest) throws -> ScalarGridSamplingResult {
        try ScalarGridSampling.execute(request, budget: .init(maximumOutputBytes: 4096, maximumSampleCount: 1024))
    }

    private func ramp() -> [UInt8] {
        var values = [UInt8]()
        for z in 0..<3 {
            for y in 0..<3 {
                for x in 0..<3 { values.append(UInt8(100*z + 10*y + x)) }
            }
        }
        return values
    }
}
