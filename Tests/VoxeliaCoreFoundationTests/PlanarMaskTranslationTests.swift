// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import Testing
import VoxeliaImaging
import VoxeliaStorage

struct PlanarMaskTranslationTests {
    @Test("packed translation matches independent membership across byte and row boundaries")
    func exactMembership() throws {
        let original = try fixture()
        for dy in -1...1 {
            for dx in -1...1 {
                let moved = try original.translated(columns: dx, rows: dy,
                    maximumPixelCount: 35, budget: .init(maximumBytes: 5))
                for row in 0..<5 {
                    for column in 0..<7 {
                        let expected = [(1, 1), (3, 2), (5, 3)].contains {
                            $0.0 + dx == column && $0.1 + dy == row
                        }
                        #expect(try moved.contains(column: column, row: row) == expected)
                    }
                }
                #expect(moved.selectedPixelCount == 3)
                let restored = try moved.translated(columns: -dx, rows: -dy,
                    maximumPixelCount: 35, budget: .init(maximumBytes: 5))
                #expect(restored.packedBits == original.packedBits)
                #expect(try moved.packedBits.byte(at: 4) & 0b11111000 == 0)
            }
        }
        #expect(original.selectedPixelCount == 3)
    }

    @Test("clipping and extreme offsets fail without changing the original")
    func refusesClipping() throws {
        let original = try fixture()
        for offset in [Int.min, Int.max, -2, 2] {
            #expect(throws: PlanarVoxelBrushError.invalidParameters) {
                try original.translated(columns: offset, rows: 0,
                    maximumPixelCount: 35, budget: .init(maximumBytes: 5))
            }
            #expect(throws: PlanarVoxelBrushError.invalidParameters) {
                try original.translated(columns: 0, rows: offset,
                    maximumPixelCount: 35, budget: .init(maximumBytes: 5))
            }
        }
        #expect(original.selectedPixelCount == 3)
    }

    @Test("work and output ceilings apply even to a zero translation")
    func budgets() throws {
        let original = try fixture()
        #expect(throws: PlanarVoxelBrushError.workLimitExceeded) {
            try original.translated(columns: 0, rows: 0, maximumPixelCount: 34, budget: .init(maximumBytes: 5))
        }
        #expect(throws: PlanarVoxelBrushError.invalidParameters) {
            try original.translated(columns: 0, rows: 0, maximumPixelCount: -1, budget: .init(maximumBytes: 5))
        }
        #expect(throws: StorageContractError.self) {
            try original.translated(columns: 0, rows: 0, maximumPixelCount: 35, budget: .init(maximumBytes: 4))
        }
    }

    @MainActor @Test("cancelled translation publishes no candidate")
    func cancellation() async throws {
        let original = try fixture()
        let task = Task {
            try original.translated(columns: 1, rows: 1, maximumPixelCount: 35, budget: .init(maximumBytes: 5))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private func fixture() throws -> PlanarBinaryMask {
        // Independent packed fixture: (1,1), (3,2), (5,3) on a 7x5 lattice.
        try .init(columns: 7, rows: 5,
            packedBits: .init(copying: [0, 1, 2, 4, 0], budget: .init(maximumBytes: 5)))
    }
}
