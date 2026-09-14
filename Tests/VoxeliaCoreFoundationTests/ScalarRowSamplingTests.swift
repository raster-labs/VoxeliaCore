// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Shared scalar execution over explicit row geometry")
struct ScalarRowSamplingTests {
    @Test("each row preserves its own world map without inventing a planar inverse")
    func rowGeometry() throws {
        let frames = try [frame(0, 0, 0), frame(1, 2, 3, reverse: true), frame(4, 5, 6)]
        let rows = try ScalarSamplingRows(frames: frames, columns: 3, columnSpacing: 0.5, maximumRowCount: 3)
        #expect(try rows.point(column: 2, row: 0, depthOffset: 0.25) == .init(x: 1, y: 0, z: 0.25))
        #expect(try rows.point(column: 2, row: 1, depthOffset: 0.25) == .init(x: 0, y: 2, z: 3.25))
        #expect(try rows.point(column: 2, row: 2, depthOffset: 0.25) == .init(x: 5, y: 5, z: 6.25))
        #expect(rows.geometryPayloadBytes == 3 * MemoryLayout<CartesianFrame3D>.stride)
        #expect(rows.pixelCount == 9)
        #expect(ScalarSamplingGeometry.rows(rows).contentIdentity == rows.contentIdentity)
    }

    @Test("oblique anisotropic reflected fields match independent scalar probes for every reduction")
    func analyticRows() throws {
        for reflected in [false, true] {
            let source = try ramp(reflected: reflected)
            let sourceFrame = source.volume.geometry.frame
            let transform = source.volume.geometry.indexToWorld
            let centers = try [FinitePoint3D(x: 0.8, y: 0.8, z: 1.1),
                               .init(x: 1.1, y: 0.8, z: 1.1), .init(x: 1.2, y: 1.2, z: 1.1)]
            let across: [(Double, Double, Double)] = [(0.6, 0.8, 0), (0, 1, 0), (-1, 0, 0)]
            let depths: [(Double, Double, Double)] = [(0, 0, 1), (1, 0, 0), (0, 0, -1)]
            func vector(_ v: (Double, Double, Double)) throws -> UnitVector3D {
                try .init(x: sourceFrame.xAxis.x*v.0 + sourceFrame.yAxis.x*v.1 + sourceFrame.zAxis.x*v.2,
                          y: sourceFrame.xAxis.y*v.0 + sourceFrame.yAxis.y*v.1 + sourceFrame.zAxis.y*v.2,
                          z: sourceFrame.xAxis.z*v.0 + sourceFrame.yAxis.z*v.1 + sourceFrame.zAxis.z*v.2)
            }
            var frames = [CartesianFrame3D]()
            for index in 0..<3 {
                let x = try vector(across[index]), z = try vector(depths[index])
                let y = try UnitVector3D(x: z.y*x.z-z.z*x.y, y: z.z*x.x-z.x*x.z, z: z.x*x.y-z.y*x.x)
                frames.append(try .init(origin: transform.transform(centers[index]), xAxis: x, yAxis: y, zAxis: z))
            }
            let geometry = try ScalarSamplingRows(frames: frames, columns: 3, columnSpacing: 0.3, maximumRowCount: 3)
            for interpolation in [ScalarInterpolation.nearest, .linear] {
                for reduction in [ScalarSampleReduction.maximum, .minimum, .mean] {
                    let request = try make(source, geometry, depth: .init(firstOffset: -0.5, lastOffset: 0.5, sampleCount: 3),
                                           interpolation: interpolation, values: .calibrated, reduction: reduction)
                    let result = try execute(request)
                    for row in 0..<3 {
                        for column in 0..<3 {
                            var samples = [Double]()
                            for offset in [-0.5, 0, 0.5] {
                                var x = centers[row].x + (Double(column)*0.3*across[row].0 + offset*depths[row].0)/2
                                var y = centers[row].y + (Double(column)*0.3*across[row].1 + offset*depths[row].1)/3
                                var z = centers[row].z + (Double(column)*0.3*across[row].2 + offset*depths[row].2)/4
                                if interpolation == .nearest {
                                    x = (x + 0.5).rounded(.down); y = (y + 0.5).rounded(.down); z = (z + 0.5).rounded(.down)
                                }
                                samples.append(500 - 2*(x+10*y+100*z))
                            }
                            let expected: Double
                            switch reduction {
                            case .maximum: expected = try #require(samples.max())
                            case .minimum: expected = try #require(samples.min())
                            case .mean: expected = samples.reduce(0,+)/3
                            }
                            let actual = try #require(result.samples[column+3*row])
                            #expect(abs(actual.value-expected) < 1e-10)
                            #expect(actual.coverage == 1)
                        }
                    }
                    #expect(result.geometry == .rows(geometry))
                    #expect(result.sourceFieldIdentity == source.fieldIdentity)
                    #expect(result.requestIdentity == request.contentIdentity)
                }
            }
        }
    }

    @Test("missing rows and partial depth coverage remain explicit")
    func coverage() throws {
        let source = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (1,1,3), values: [10,20,30],
            storedValueExclusion: .init(inclusiveLowerBound: 20, upperBound: 20)))
        let rows = try ScalarSamplingRows(frames: [frame(0,0,0.5), frame(0,0,1), frame(10,0,0)],
            columns: 1, columnSpacing: 1, maximumRowCount: 3)
        let result = try execute(make(source, rows))
        #expect(result.samples[0]?.value == 10 && result.samples[0]?.coverage == 0.5)
        #expect(result.samples[1] == nil && result.samples[2] == nil)
        let depth = try ScalarSamplingDepth(firstOffset: -0.5, lastOffset: 1.5, sampleCount: 3)
        let weighted = try execute(make(source, rows, depth: depth))
        // First row samples z=0,1,2; the excluded middle contributes no value.
        #expect(weighted.samples[0]?.value == 20 && weighted.samples[0]?.coverage == 2.0/3.0)
        // Second row samples z=.5,1.5,2.5 with weights .5,.5,1.
        #expect(weighted.samples[1]?.value == 25 && weighted.samples[1]?.coverage == 2.0/3.0)
    }

    @Test("nonlinear value pipelines transform included voxels before interpolation and reduction")
    func nonlinearPipeline() throws {
        let source = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (1,1,3), values: [0,2,0]))
        let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: .init(
            domain: .init("voxelia.tests.row-domain.v1"), canonicalPayload: [0])), unit: nil, provenance: nil)
        let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .lookupTable(.init(inputOrigin: 0,inputStep: 1,values: [0,1,4],interpolation: .linear)))
        let rows = try ScalarSamplingRows(frames: [frame(0,0,0),frame(0,0,0.5)], columns: 1,
            columnSpacing: 1, maximumRowCount: 2)
        // Row 0: transformed source samples 0,4,0 average to 4/3.
        // Row 1: interpolate transformed samples at z=.5,1.5,2.5: 2,2,0.
        // Transforming interpolated stored values instead would give 1,1,0.
        let result = try execute(make(source, rows, depth: .init(firstOffset: 0,lastOffset: 2,sampleCount: 3),
            values: .pipeline(pipeline)))
        #expect(abs(try #require(result.samples[0]).value - 4.0/3.0) < 1e-14)
        #expect(abs(try #require(result.samples[1]).value - 4.0/3.0) < 1e-14)
        #expect(result.samples.allSatisfy { $0?.coverage == 1 })
    }

    @Test("compact planes and the compatibility API retain identical requests and outputs")
    func planeCompatibility() throws {
        let source = try ramp(reflected: false)
        let grid = try ScalarSamplingGrid(frame: frame(10,-20,34), columns: 3, rows: 3, columnSpacing: 0.3, rowSpacing: 0.3)
        for values in [ScalarSamplingValues.stored, .calibrated] {
            for reduction in [ScalarSampleReduction.maximum, .minimum, .mean] {
                let depth = try ScalarSamplingDepth(firstOffset: -0.5, lastOffset: 0.5, sampleCount: 3)
                let legacyAPI = try ScalarGridSamplingRequest(field: source, grid: grid, depth: depth,
                    interpolation: .linear, values: values, reduction: reduction)
                let general = try ScalarSamplingRequest(field: source, geometry: .plane(grid), depth: depth,
                    interpolation: .linear, values: values, reduction: reduction)
                let old = try ScalarGridSampling.execute(legacyAPI, budget: budget())
                let new = try execute(general)
                #expect(legacyAPI.contentIdentity == general.contentIdentity)
                #expect(old.samples == new.samples && old.contentIdentity == new.contentIdentity)
                #expect(old.outputPayloadBytes == new.outputPayloadBytes)
            }
        }
    }

    @Test("invalid row counts, spacing, indices and unrepresentable extents refuse")
    func geometryRefusals() throws {
        let f = try frame(0,0,0)
        #expect(throws: ScalarSamplingGeometryRefusal.invalidRowLimit) {
            try ScalarSamplingRows(frames: [f], columns: 1, columnSpacing: 1, maximumRowCount: 0)
        }
        #expect(throws: ScalarSamplingGeometryRefusal.rowLimitExceeded) {
            try ScalarSamplingRows(frames: [f,f], columns: 1, columnSpacing: 1, maximumRowCount: 1)
        }
        #expect(throws: ImagingContractError.invalidSamplingGrid) {
            try ScalarSamplingRows(frames: [], columns: 1, columnSpacing: 1, maximumRowCount: 1)
        }
        for spacing in [0.0, -1, .nan, .infinity] {
            #expect(throws: ImagingContractError.invalidSamplingGrid) {
                try ScalarSamplingRows(frames: [f], columns: 2, columnSpacing: spacing, maximumRowCount: 1)
            }
        }
        #expect(throws: ImagingContractError.samplingWorkOverflow) {
            try ScalarSamplingRows(frames: [f,f], columns: Int.max, columnSpacing: 1, maximumRowCount: 2)
        }
        #expect(throws: ImagingContractError.invalidSamplingGrid) {
            try ScalarSamplingRows(frames: [frame(1e308,0,0)], columns: 3, columnSpacing: 1e308, maximumRowCount: 1)
        }
        let rows = try ScalarSamplingRows(frames: [f], columns: 1, columnSpacing: 1, maximumRowCount: 1)
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .x, index: 1, upperBound: 1)) { try rows.point(column: 1,row: 0) }
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .y, index: -1, upperBound: 1)) { try rows.point(column: 0,row: -1) }
        #expect(throws: ImagingContractError.invalidSamplingGrid) { try rows.point(column: 0,row: 0,depthOffset: .nan) }
    }

    @Test("interior row depth extents are validated rather than just raster corners")
    func interiorDepthRefusal() throws {
        let rows = try ScalarSamplingRows(frames: [frame(0,0,0),frame(0,0,1e308),frame(0,0,0)],
            columns: 1, columnSpacing: 1, maximumRowCount: 3)
        #expect(throws: ImagingContractError.invalidSamplingGrid) {
            try make(ramp(reflected: false), rows, depth: .init(firstOffset: 1e308, lastOffset: 1e308, sampleCount: 1))
        }
    }

    @Test("output and sample ceilings refuse before allocation even for unavailable rows")
    func executionRefusals() throws {
        let rows = try ScalarSamplingRows(frames: [frame(100,0,0),frame(100,0,0)], columns: 2, columnSpacing: 1, maximumRowCount: 2)
        let request = try make(ramp(reflected: false), rows)
        let bytes = 4 * MemoryLayout<ScalarSample?>.stride
        #expect(throws: ImagingContractError.samplingBudgetExceeded(field: .outputBytes, required: bytes, maximum: bytes-1)) {
            try ScalarSampling.execute(request, budget: .init(maximumOutputBytes: bytes-1, maximumSampleCount: 4))
        }
        #expect(throws: ImagingContractError.samplingBudgetExceeded(field: .sampleCount, required: 4, maximum: 3)) {
            try ScalarSampling.execute(request, budget: .init(maximumOutputBytes: bytes, maximumSampleCount: 3))
        }
        let huge = try make(request.field, rows, depth: .init(firstOffset: 0,lastOffset: 1,sampleCount: Int.max))
        #expect(throws: ImagingContractError.samplingWorkOverflow) { try execute(huge) }
    }

    @Test("row order and axes bind identity and one hundred repeated results are exact")
    func identities() throws {
        let frames = try [frame(10,-20,34),frame(10,-20,35)]
        let rows = try ScalarSamplingRows(frames: frames, columns: 2, columnSpacing: 0.25, maximumRowCount: 2)
        let request = try make(ramp(reflected: false), rows)
        let result = try execute(request)
        let expanded = try ScalarSamplingRows(frames: frames, columns: 2, columnSpacing: 0.25, maximumRowCount: 100)
        #expect(rows == expanded)
        let reversed = try ScalarSamplingRows(frames: frames.reversed(), columns: 2, columnSpacing: 0.25, maximumRowCount: 2)
        #expect(reversed.contentIdentity != rows.contentIdentity)
        let altered = try ScalarSamplingRows(frames: [frame(10,-20,34,reverse: true),frames[1]], columns: 2, columnSpacing: 0.25, maximumRowCount: 2)
        #expect(altered.contentIdentity != rows.contentIdentity)
        for _ in 0..<100 {
            let repeatResult = try execute(request)
            #expect(repeatResult.samples == result.samples && repeatResult.contentIdentity == result.contentIdentity)
        }
        #expect(try ScalarSampling.execute(request, budget: .init(maximumOutputBytes: 100_000,maximumSampleCount: 100_000)).contentIdentity == result.contentIdentity)
        #expect(try make(request.field, rows, values: .calibrated).contentIdentity != request.contentIdentity)
    }

    @Test("cancelled geometry, request and execution do not publish")
    @MainActor func cancellation() async throws {
        let frames = try [frame(0,0,0)]
        let rows = try ScalarSamplingRows(frames: frames, columns: 1, columnSpacing: 1, maximumRowCount: 1)
        let source = try ramp(reflected: false)
        let request = try make(source, rows)
        let geometry = Task { @MainActor in try ScalarSamplingRows(frames: frames, columns: 1,columnSpacing: 1,maximumRowCount: 1) }
        geometry.cancel()
        await #expect(throws: CancellationError.self) { try await geometry.value }
        let plan = Task { @MainActor in try make(source, rows) }
        plan.cancel()
        await #expect(throws: CancellationError.self) { try await plan.value }
        let run = Task { @MainActor in try execute(request) }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
    }

    private func frame(_ x: Double, _ y: Double, _ z: Double, reverse: Bool = false) throws -> CartesianFrame3D {
        try .init(origin: .init(x:x,y:y,z:z), xAxis: .init(x:reverse ? -1 : 1,y:0,z:0),
                  yAxis: .init(x:0,y:1,z:0), zAxis: .init(x:0,y:0,z:1))
    }
    private func ramp(reflected: Bool) throws -> ScalarImageField {
        var values = [UInt8]()
        for z in 0..<3 { for y in 0..<3 { for x in 0..<3 { values.append(UInt8(x+10*y+100*z)) } } }
        let base = try PH03Fixture.volume(dimensions: (3,3,3),values: values)
        let sign = reflected ? -1.0 : 1.0
        let geometry = try VoxelCenterGeometry(dimensions: base.layout.dimensions,
            origin: .init(x:10,y:-20,z:30),xDirection: .init(x:0.6*sign,y:0.8*sign,z:0),
            yDirection: .init(x:-0.8,y:0.6,z:0),zDirection: .init(x:0,y:0,z:1),spacing: .init(x:2,y:3,z:4))
        return try .init(sourceVolume: .init(storage: base.storage,layout: base.layout,byteOrder: base.byteOrder,
            significantBits: base.significantBits,calibration: .init(slope:-2,intercept:500),polarity: base.polarity,
            geometry: geometry,sourceIdentity: base.sourceIdentity))
    }
    private func make(_ field: ScalarImageField, _ rows: ScalarSamplingRows,
                      depth: ScalarSamplingDepth? = nil, interpolation: ScalarInterpolation = .linear,
                      values: ScalarSamplingValues = .stored, reduction: ScalarSampleReduction = .mean) throws -> ScalarSamplingRequest {
        try .init(field: field,geometry: .rows(rows),depth: depth ?? .init(firstOffset:0,lastOffset:0,sampleCount:1),
                  interpolation: interpolation,values: values,reduction: reduction)
    }
    private func budget() throws -> ScalarGridSamplingBudget { try .init(maximumOutputBytes:4096,maximumSampleCount:1000) }
    private func execute(_ request: ScalarSamplingRequest) throws -> ScalarSamplingResult {
        try ScalarSampling.execute(request,budget: budget())
    }
}
