// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests requires Apple Silicon ARM64.")
#endif

import Testing
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Planar mask and localized path editing")
struct NativePlanarEditingTests {
    @Test("draw and erase preserve disconnected exact membership and parent bits")
    func maskMembership() throws {
        let empty = try PlanarBinaryMask.empty(columns: 8, rows: 4, budget: .init(maximumBytes: 4))
        let diagonal = try stroke(empty, [(0, 0), (2, 2)], radius: 0.1)
        #expect(diagonal.selectedPixelCount == 3 && empty.selectedPixelCount == 0)
        let erased = try stroke(diagonal, [(1, 1)], radius: 0.1, included: false)
        #expect(erased.selectedPixelCount == 2 && diagonal.selectedPixelCount == 3)
        for row in 0..<4 {
            for column in 0..<8 {
                #expect(try erased.contains(column: column, row: row) == ((column == 0 && row == 0)
                    || (column == 2 && row == 2)))
            }
        }
        let region = try PlanarSampleRegion.mask(erased)
        #expect(region.areaInGridUnits == 2)
        #expect(try region.contains(.init(x: -0.5, y: -0.5)))
        #expect(try !region.contains(.init(x: 0.5, y: 0)))
        #expect(try !region.contains(.init(x: 7.5, y: 0)))
        let restored = try PlanarBinaryMask(columns: 8, rows: 4, packedBits: erased.packedBits)
        #expect(restored.contentIdentity == erased.contentIdentity && restored.selectedPixelCount == 2)
        let runs = try erased.runs(maximumRunCount: 2, maximumPixelCount: 32)
        #expect(runs.map(\.row) == [0, 2] && runs.map(\.firstColumn) == [0, 2])
        #expect(runs.allSatisfy { $0.columnCount == 1 })
    }

    @Test("capsules clip to the plane and erase splits horizontal runs")
    func maskRuns() throws {
        let empty = try PlanarBinaryMask.empty(columns: 8, rows: 4, budget: .init(maximumBytes: 4))
        let row = try stroke(empty, [(-2, 1), (4, 1)], radius: 0.49)
        #expect(row.selectedPixelCount == 5)
        let split = try stroke(row, [(2, 1)], radius: 0.49, included: false)
        let runs = try split.runs(maximumRunCount: 2, maximumPixelCount: 32)
        #expect(runs.map(\.firstColumn) == [0, 3] && runs.map(\.columnCount) == [2, 2])
        let outside = try stroke(split, [(-5, -5)], radius: 0.1)
        #expect(outside.contentIdentity == split.contentIdentity)
        #expect(throws: PlanarVoxelBrushError.outputLimitExceeded) {
            try split.runs(maximumRunCount: 1, maximumPixelCount: 32)
        }
        #expect(throws: PlanarVoxelBrushError.workLimitExceeded) {
            try split.runs(maximumRunCount: 2, maximumPixelCount: 31)
        }
    }

    @Test("mask work, edit payload, output storage and padding are admitted")
    func maskLimits() throws {
        #expect(throws: StorageContractError.self) {
            try PlanarBinaryMask.empty(columns: 8, rows: 4, budget: .init(maximumBytes: 3))
        }
        let empty = try PlanarBinaryMask.empty(columns: 8, rows: 4, budget: .init(maximumBytes: 4))
        #expect(throws: PlanarVoxelBrushError.outputLimitExceeded) {
            try empty.applyingStroke(points: [.zero], radius: 1, included: true, maximumPointCount: 1,
                maximumTests: 32, maximumEdits: 32, maximumScratchBytes: 0, budget: .init(maximumBytes: 4))
        }
        #expect(throws: PlanarVoxelBrushError.workLimitExceeded) {
            try empty.applyingStroke(points: [.zero], radius: 1, included: true, maximumPointCount: 1,
                maximumTests: 31, maximumEdits: 32, maximumScratchBytes: 4096, budget: .init(maximumBytes: 4))
        }
        #expect(throws: ImagingContractError.invalidBinaryMaskPadding) {
            try PlanarBinaryMask(columns: 1, rows: 1,
                packedBits: .init(adopting: [128], budget: .init(maximumBytes: 1)))
        }
    }

    @Test("sparse edge gains local controls with analytic compact-support weights")
    func deformation() throws {
        let operation = try PlanarPathDeformation(center: .zero, translation: .init(x: 0, y: 1),
            radius: 1, maximumSegmentLength: 0.5)
        let input = try [FinitePoint2D(x: -2, y: 0), .init(x: 2, y: 0)]
        let output = try operation.applying(to: input, closed: false, maximumPointCount: 7)
        #expect(output == (try [FinitePoint2D(x: -2, y: 0), .init(x: -1, y: 0), .init(x: -0.5, y: 0.5),
            .init(x: 0, y: 1), .init(x: 0.5, y: 0.5), .init(x: 1, y: 0), .init(x: 2, y: 0)]))
        #expect(throws: PlanarPathDeformationError.pointLimitExceeded) {
            try operation.applying(to: input, closed: false, maximumPointCount: 6)
        }
        #expect(input.count == 2)
    }

    @Test("closed paths retain their original corners; distant and zero-displacement paths stay exact")
    func locality() throws {
        let input = try [FinitePoint2D(x: 0, y: 0), .init(x: 2, y: 0), .init(x: 2, y: 2), .init(x: 0, y: 2)]
        let operation = try PlanarPathDeformation(center: .zero, translation: .init(x: 0.1, y: 0.1),
            radius: 0.5, maximumSegmentLength: 0.25)
        let output = try operation.applying(to: input, closed: true, maximumPointCount: 16)
        #expect(output.first == (try .init(x: 0.1, y: 0.1)))
        for point in input.dropFirst() { #expect(output.contains(point)) }
        _ = try SimplePolygon2D(vertices: output, maximumVertexCount: 16, boundaryTolerance: 0)
        let distant = try PlanarPathDeformation(center: .init(x: -10, y: -10), translation: .init(x: 2, y: 3),
            radius: 1, maximumSegmentLength: 0.1)
        #expect(try distant.applying(to: input, closed: true, maximumPointCount: 4) == input)
        let stationary = try PlanarPathDeformation(center: .zero, translation: .zero,
            radius: 10, maximumSegmentLength: 0.001)
        #expect(try stationary.applying(to: input, closed: true, maximumPointCount: 4) == input)
    }

    @Test("invalid deformation controls and unrepresentable subdivision refuse")
    func deformationLimits() throws {
        #expect(throws: PlanarPathDeformationError.invalidParameters) {
            try PlanarPathDeformation(center: .zero, translation: .zero, radius: .infinity, maximumSegmentLength: 1)
        }
        let operation = try PlanarPathDeformation(center: .zero, translation: .init(x: 0, y: 1),
            radius: 1, maximumSegmentLength: .leastNonzeroMagnitude)
        #expect(throws: PlanarPathDeformationError.pointLimitExceeded) {
            try operation.applying(to: [.init(x: -2, y: 0), .init(x: 2, y: 0)], closed: false, maximumPointCount: 100)
        }
        #expect(throws: PlanarPathDeformationError.invalidParameters) {
            try operation.applying(to: [.zero], closed: true, maximumPointCount: 100)
        }
    }

    @MainActor @Test("cancelled editing returns no candidate", arguments: [0, 1, 2])
    func cancellation(kind: Int) async throws {
        let mask = try PlanarBinaryMask.empty(columns: 8, rows: 4, budget: .init(maximumBytes: 4))
        let operation = try PlanarPathDeformation(center: .zero, translation: .init(x: 0, y: 1),
            radius: 1, maximumSegmentLength: 0.5)
        let task = Task {
            if kind == 0 { _ = try stroke(mask, [(0, 0)], radius: 1) }
            else if kind == 1 { _ = try mask.runs(maximumRunCount: 10, maximumPixelCount: 32) }
            else { _ = try operation.applying(to: [.zero, .init(x: 1, y: 0)], closed: false, maximumPointCount: 10) }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func stroke(_ mask: PlanarBinaryMask, _ points: [(Double, Double)], radius: Double,
                        included: Bool = true) throws -> PlanarBinaryMask {
        try mask.applyingStroke(points: points.map { try .init(x: $0.0, y: $0.1) }, radius: radius,
            included: included, maximumPointCount: 16, maximumTests: 1024, maximumEdits: 32,
            maximumScratchBytes: 4096, budget: .init(maximumBytes: 4))
    }
}
