// SPDX-License-Identifier: MIT
import Testing
import VoxeliaCore
import VoxeliaCPU
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Plane mask reference compositing")
struct PlaneMaskReferenceTests {
    @Test("last overlapping style tints linear classification without replacing scalar coverage")
    func orderedTint() throws {
        let source = try PH03Fixture.volume(dimensions: (4, 1, 1), values: [1, 1, 1, 1])
        let selection = try selection(source, bits: [0b0101, 0b0011])
        let overlay = try RenderPlaneMasking(selection: selection, depth: depth(0), reduction: .any)
        let request = try request(source, columns: 4, masking: overlay)
        let output = try channels(render(request))
        #expect(output == [0.375, 0.375, 0.625, 1, 0.375, 0.375, 0.625, 1,
            0.75, 0.25, 0.25, 1, 0.5, 0.5, 0.5, 1])
        #expect(try source.storedInteger(x: 0, y: 0, z: 0) == 1)
        let plain = try self.request(source, columns: 4)
        #expect(plain.contentIdentity != request.contentIdentity)
        #expect(try channels(render(plain)) == Array(repeating: [0.5, 0.5, 0.5, 1], count: 4).flatMap { $0 })
        #expect(try render(request).readback.contentIdentity == render(request).readback.contentIdentity)
    }

    @Test("excluded and partial scalar support remain authoritative under overlay and isolation")
    func exclusionAndCoverage() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [0, 1],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let selection = try selection(source, bits: [3], visible: 0)
        let overlay = try RenderPlaneMasking(selection: selection, depth: depth(0), reduction: .any)
        let background = try RenderLinearRGBA(red: 0, green: 0, blue: 1, opacity: 0.5)
        let missing = try request(source, masking: overlay, background: background)
        #expect(try channels(render(missing)) == [0, 0, 0.5, 0.5])
        let partial = try request(source, origin: .init(x: 0.5, y: 0, z: 0),
            masking: overlay, background: background)
        #expect(try channels(render(partial)) == [0.375, 0.125, 0.375, 0.75])
        let hiddenSelection = try self.selection(source, bits: [1], visible: 0)
        let hidden = try RenderPlaneMasking(selection: hiddenSelection, depth: depth(0), reduction: .any)
        let rejected = try request(source, origin: .init(x: 0.5, y: 0, z: 0),
            masking: hidden, background: background)
        #expect(try channels(render(rejected)) == [0, 0, 0.5, 0.5])
    }

    @Test("categorical plane/union/intersection depth is explicit for all scalar projection modes")
    func explicitDepth() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [0, 1, 2])
        let selected = try selection(source, bits: [2])
        let slab = try ScalarSamplingDepth(firstOffset: 0, lastOffset: 2, sampleCount: 3)
        let union = try RenderPlaneMasking(selection: selected, depth: slab, reduction: .any)
        let intersection = try RenderPlaneMasking(selection: selected, depth: slab, reduction: .all)
        let reference = try RenderPlaneMasking(selection: selected, depth: depth(0), reduction: .any)
        #expect(Set([union.contentIdentity, intersection.contentIdentity, reference.contentIdentity]).count == 3)
        for (mode, gray) in [(ScalarSampleReduction.maximum, 1.0), (.minimum, 0), (.mean, 0.5)] {
            let combined = try request(source, scalarDepth: slab, reduction: mode, masking: union)
            #expect(try channels(render(combined)) == [gray * 0.5 + 0.5, gray * 0.5, gray * 0.5, 1])
            let all = try request(source, scalarDepth: slab, reduction: mode, masking: intersection)
            let plane = try request(source, scalarDepth: slab, reduction: mode, masking: reference)
            #expect(try channels(render(all)) == [gray, gray, gray, 1])
            #expect(try channels(render(plane)) == [gray, gray, gray, 1])
        }
        let tie = try RenderPlaneMasking(selection: selected, depth: depth(0.5), reduction: .any)
        let request = try self.request(source, masking: tie)
        #expect(try channels(render(request)) == [0.5, 0, 0, 1])
    }

    @Test("nearest support is half-open and mask geometry is independent of the scalar source")
    func originalGeometryAndOutside() throws {
        let scalar = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [1, 1, 1])
        let field = try PH03Fixture.volume(dimensions: .init(x: 1, y: 1, z: 1), values: [1],
            origin: .init(x: 1, y: 0, z: 0), spacing: .init(x: 2, y: 1, z: 1))
        for outside in [false, true] {
            let selection = try selection(field, bits: [1], visible: 0, outside: outside)
            let overlay = try RenderPlaneMasking(selection: selection, depth: depth(0), reduction: .any)
            let request = try self.request(scalar, columns: 3, masking: overlay)
            // Mask physical support is [0,2): x=0 is included, x=2 is outside.
            let expected: [Double] = [0.75, 0.25, 0.25, 1, 0.75, 0.25, 0.25, 1]
                + (outside ? [0.5, 0.5, 0.5, 1] : [0, 0, 0, 0])
            #expect(try channels(render(request)) == expected)
        }
    }

    @Test("work and prepared sampler payload are bounded before execution, including overflow")
    func budgets() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 3), values: [0, 1, 2])
        let selection = try selection(source, bits: [2], visible: 0)
        let slab = try ScalarSamplingDepth(firstOffset: 0, lastOffset: 2, sampleCount: 3)
        let masking = try RenderPlaneMasking(selection: selection, depth: slab, reduction: .any)
        let request = try self.request(source, scalarDepth: slab, masking: masking)
        let bytes = MemoryLayout<ScalarSample?>.stride + 32 + (try masking.samplerPayloadBytes)
        let exact = try ScalarPlaneReferenceBudget(maximumPixelCount: 1, maximumSampleCount: 9, maximumWorkingBytes: bytes)
        let result = try ReferenceScalarPlaneRenderer.render(request, budget: exact)
        #expect(result.admittedSamples == 9 && result.executionResult.accountedSamples == 9)
        #expect(result.workingPayloadBytes == bytes)
        #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try ReferenceScalarPlaneRenderer.render(request,
                budget: .init(maximumPixelCount: 1, maximumSampleCount: 8, maximumWorkingBytes: bytes))
        }
        #expect(throws: ScalarPlaneContractError.workingByteBudgetExceeded) {
            try ReferenceScalarPlaneRenderer.render(request,
                budget: .init(maximumPixelCount: 1, maximumSampleCount: 9, maximumWorkingBytes: bytes - 1))
        }
        let huge = try RenderPlaneMasking(selection: selection,
            depth: .init(firstOffset: 0, lastOffset: 1, sampleCount: Int.max), reduction: .all)
        #expect(throws: ScalarPlaneContractError.workOverflow) { try huge.maximumSampleCount(pixelCount: 1) }
    }

    func selection(_ source: NativeScalarVolume, bits: [UInt8], visible: Int? = nil,
                           outside: Bool = false) throws -> RenderVolumeMasking {
        let masks = try bits.map {
            try BinaryVoxelMask(packedBits: .init(copying: [$0], budget: .init(maximumBytes: 1)),
                geometry: source.geometry, sourceIdentity: source.sourceIdentity)
        }
        let colors = [try RenderLinearRGBA(red: 1, green: 0, blue: 0, opacity: 0.5),
            try .init(red: 0, green: 0, blue: 1, opacity: 0.25)]
        return try .init(data: .init(masks: masks, maximumMaskCount: 2, maximumPackedBytes: 2),
            visibilityMaskIndex: visible, visibleOutsideMask: outside,
            appearances: masks.indices.map { .init(maskIndex: $0, value: colors[$0]) }, maximumAppearanceCount: 2)
    }

    func depth(_ value: Double) throws -> ScalarSamplingDepth {
        try .init(firstOffset: value, lastOffset: value, sampleCount: 1)
    }

    func request(_ source: NativeScalarVolume, columns: Int = 1, origin: FinitePoint3D? = nil, spacing: Double = 1,
                         scalarDepth: ScalarSamplingDepth? = nil, reduction: ScalarSampleReduction = .mean,
                         interpolation: ScalarInterpolation = .linear,
                         masking: RenderPlaneMasking? = nil, background: RenderLinearRGBA? = nil)
        throws -> ScalarPlaneRenderRequest {
        let grid = try ScalarSamplingGrid(frame: .init(origin: origin ?? .init(x: 0, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
            columns: columns, rows: 1, columnSpacing: spacing, rowSpacing: 1)
        return try .init(sampling: .init(field: .init(sourceVolume: source), grid: grid,
            depth: scalarDepth ?? depth(0), interpolation: interpolation, values: .stored, reduction: reduction),
            displayMapping: .window(.init(centre: 1, width: 2, function: .linearExact)),
            mappingColorEncoding: .linearSRGB, coverage: .weightedCoverage,
            background: background ?? .init(red: 0, green: 0, blue: 0, opacity: 0),
            outputProfile: .linearPremultipliedRGBA64, outputIntent: .offscreenReadback, masking: masking)
    }

    func render(_ request: ScalarPlaneRenderRequest) throws -> ScalarPlaneReferenceResult {
        try ReferenceScalarPlaneRenderer.render(request,
            budget: .init(maximumPixelCount: 16, maximumSampleCount: 128, maximumWorkingBytes: 8192))
    }

    func channels(_ result: ScalarPlaneReferenceResult) throws -> [Double] {
        try stride(from: 0, to: result.readback.storage.count, by: 8).map { start in
            var bits: UInt64 = 0
            for byte in 0..<8 { bits |= UInt64(try result.readback.storage.byte(at: start + byte)) << (byte * 8) }
            return Double(bitPattern: bits)
        }
    }
}
