// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

struct BinaryMaskMembershipEditingTests {
    @Test("ordered edits preserve input, geometry, packing and final padding")
    func orderedEdits() throws {
        let source = try mask()
        let edits = [edit(0, false), edit(7, true), edit(8, true), edit(17, true), edit(7, false)]
        let result = try source.applying(edits, maximumEdits: 5, budget: .init(maximumBytes: 3))
        #expect(result.geometry == source.geometry)
        #expect(result.selectedVoxelCount == 2)
        #expect(try (0..<3).map { try result.storage.byte(at: $0) } == [0, 1, 2])
        #expect(try (0..<3).map { try source.storage.byte(at: $0) } == [1, 0, 0])
        for index in 0..<18 {
            #expect(try result.contains(x: index % 3, y: (index / 3) % 3, z: index / 9)
                    == (index == 8 || index == 17))
        }
        let roomy = try source.applying(edits, maximumEdits: 100, budget: .init(maximumBytes: 100))
        #expect(roomy == result)
        let reversed = try source.applying(Array(edits.reversed()), maximumEdits: 5, budget: .init(maximumBytes: 3))
        #expect(try reversed.contains(x: 1, y: 2, z: 0))
        #expect(reversed.fieldIdentity != result.fieldIdentity)
    }

    @Test("empty preserves identity; nonempty no-op retains ordered provenance")
    func identity() throws {
        let source = try mask()
        #expect(try source.applying([], maximumEdits: 0, budget: .init(maximumBytes: 0)) == source)
        let result = try source.applying([edit(0, true)], maximumEdits: 1, budget: .init(maximumBytes: 3))
        #expect(result.contentIdentity == source.contentIdentity)
        #expect(result.fieldIdentity != source.fieldIdentity)
        let redundant = try source.applying([edit(0, true), edit(0, true)], maximumEdits: 2,
                                            budget: .init(maximumBytes: 3))
        #expect(redundant.contentIdentity == result.contentIdentity)
        #expect(redundant.fieldIdentity != result.fieldIdentity)
    }

    @Test("limits and every coordinate boundary refuse without modifying input")
    func refusals() throws {
        let source = try mask()
        #expect(throws: BinaryMaskEditingError.invalidEditLimit) {
            try source.applying([], maximumEdits: -1, budget: .init(maximumBytes: 0))
        }
        #expect(throws: BinaryMaskEditingError.editLimitExceeded) {
            try source.applying([edit(0, false)], maximumEdits: 0, budget: .init(maximumBytes: 3))
        }
        #expect(throws: StorageContractError.budgetExceeded(requested: 3, maximum: 2)) {
            try source.applying([edit(0, false)], maximumEdits: 1, budget: .init(maximumBytes: 2))
        }
        for voxel in [VoxelSelectionSeed(x: -1, y: 0, z: 0), .init(x: 3, y: 0, z: 0),
                      .init(x: 0, y: -1, z: 0), .init(x: 0, y: 3, z: 0),
                      .init(x: 0, y: 0, z: -1), .init(x: 0, y: 0, z: 2),
                      .init(x: Int.max, y: Int.min, z: 0)] {
            #expect(throws: BinaryMaskEditingError.voxelOutsideGeometry) {
                try source.applying([edit(0, false), .init(voxel: voxel, included: true)],
                                    maximumEdits: 2, budget: .init(maximumBytes: 3))
            }
        }
        #expect(try source.storage.byte(at: 0) == 1)
        #expect(BinaryMaskEditingRefusalRegistry.all.count == 3)
    }

    @Test("pre-cancelled edit cannot publish even an empty operation")
    func cancellation() async throws {
        let source = try mask()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try source.applying([], maximumEdits: 0, budget: .init(maximumBytes: 0))
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("cancelled edit published")
        } catch is CancellationError {
            #expect(try source.storage.byte(at: 0) == 1)
        }
    }

    private func edit(_ flat: Int, _ included: Bool) -> VoxelMembershipEdit {
        .init(voxel: .init(x: flat % 3, y: (flat / 3) % 3, z: flat / 9), included: included)
    }

    private func mask() throws -> BinaryVoxelMask {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 3, z: 2),
            origin: .init(x: 10, y: -4, z: 8), xDirection: .init(x: 0, y: 1, z: 0),
            yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 2, y: 3, z: 4))
        return try BinaryVoxelMask(packedBits: .init(adopting: [1, 0, 0], budget: .init(maximumBytes: 3)),
            geometry: geometry, sourceIdentity: .init(domain: VoxeliaDigestDomain("voxelia.test.membership.v1"),
                                                      canonicalPayload: [1]))
    }
}
