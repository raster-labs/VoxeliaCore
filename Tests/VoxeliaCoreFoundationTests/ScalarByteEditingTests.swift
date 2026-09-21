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
import VoxeliaStorage

struct ScalarByteEditingTests {
    @Test("exact ordered bytes preserve input and interpretation, with budget-independent provenance")
    func exact() throws {
        let base = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 37, 100, 12, 50, 80, 25, 255])
        let source = try NativeScalarVolume(storage: base.storage, layout: base.layout, byteOrder: .bigEndian,
            significantBits: base.significantBits, calibration: .init(slope: 2, intercept: -3),
            polarity: base.polarity, geometry: base.geometry, sourceIdentity: base.sourceIdentity)
        let edits = [VoxelByteEdit(voxel: .init(x: 1, y: 0, z: 0), value: 255),
                     .init(voxel: .init(x: 1, y: 1, z: 1), value: 0),
                     .init(voxel: .init(x: 1, y: 0, z: 0), value: 41)]
        let result = try source.applying(edits, maximumEdits: 3, budget: .init(maximumBytes: 8))
        #expect(try (0..<8).map { try result.storage.byte(at: $0) } == [0, 41, 100, 12, 50, 80, 25, 0])
        #expect(try source.storage.byte(at: 1) == 37 && source.storage.byte(at: 7) == 255)
        #expect(result.geometry == source.geometry && result.layout == source.layout)
        #expect(result.calibration == source.calibration && result.polarity == source.polarity)
        #expect(result.storedValueExclusion == source.storedValueExclusion)
        #expect(result.byteOrder == source.byteOrder && result.significantBits == source.significantBits)
        #expect(result == (try source.applying(edits, maximumEdits: 100, budget: .init(maximumBytes: 100))))
        let reversed = try source.applying(edits.reversed(), maximumEdits: 3, budget: .init(maximumBytes: 8))
        #expect(try reversed.storage.byte(at: 1) == 255)
        #expect(result.sourceIdentity != reversed.sourceIdentity)
        #expect(try source.applying([], maximumEdits: 0, budget: .init(maximumBytes: 0)) == source)
        let noOp = try source.applying([.init(voxel: .init(x: 0, y: 0, z: 0), value: 0)],
            maximumEdits: 1, budget: .init(maximumBytes: 8))
        #expect(noOp.contentIdentity == source.contentIdentity && noOp.sourceIdentity != source.sourceIdentity)
    }

    @Test("invalid coordinates and budgets refuse without changing source")
    func refusals() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 1, 2, 3, 4, 5, 6, 7])
        for voxel in [VoxelSelectionSeed(x: -1, y: 0, z: 0), .init(x: 2, y: 0, z: 0),
                      .init(x: 0, y: -1, z: 0), .init(x: 0, y: 2, z: 0),
                      .init(x: 0, y: 0, z: -1), .init(x: 0, y: 0, z: 2),
                      .init(x: Int.max, y: Int.min, z: 0)] {
            #expect(throws: ScalarByteEditingError.voxelOutsideGeometry) {
                try source.applying([.init(voxel: voxel, value: 12)], maximumEdits: 1, budget: .init(maximumBytes: 8))
            }
        }
        let edit = VoxelByteEdit(voxel: .init(x: 0, y: 0, z: 0), value: 37)
        #expect(throws: ScalarByteEditingError.invalidEditLimit) {
            try source.applying([], maximumEdits: -1, budget: .init(maximumBytes: 8))
        }
        #expect(throws: ScalarByteEditingError.editLimitExceeded) {
            try source.applying([edit], maximumEdits: 0, budget: .init(maximumBytes: 8))
        }
        #expect(throws: StorageContractError.budgetExceeded(requested: 8, maximum: 7)) {
            try source.applying([edit], maximumEdits: 1, budget: .init(maximumBytes: 7))
        }
        #expect(try source.storage.byte(at: 0) == 0)
        #expect(ScalarByteEditingRefusalRegistry.all.count == 4)
    }

    @Test("signed, non-scalar and partial-bit data are not silently reinterpreted")
    func representation() throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [37])
        let layouts: [(NativeScalarEncoding, VolumeComponentMetadata, SignificantBitLayout)] = try [
            (.signedInteger8, .scalar, .fullWidth(for: .signedInteger8)),
            (.unsignedInteger8, .init(interpretation: .label), .fullWidth(for: .unsignedInteger8)),
            (.unsignedInteger8, .scalar, .init(bitsStored: 7, highBit: 6, allocatedBits: 8))
        ]
        for (encoding, component, bits) in layouts {
            let candidate = try NativeScalarVolume(storage: source.storage,
                layout: .init(dimensions: source.geometry.dimensions, encoding: encoding, components: [component]),
                byteOrder: source.byteOrder, significantBits: bits, calibration: source.calibration,
                polarity: source.polarity, geometry: source.geometry, sourceIdentity: source.sourceIdentity)
            #expect(throws: ScalarByteEditingError.unsupportedRepresentation) {
                try candidate.applying([], maximumEdits: 0, budget: .init(maximumBytes: 0))
            }
        }
    }

    @Test("cancelled edits cannot publish, including an empty operation")
    func cancellation() async throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [37])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try source.applying([], maximumEdits: 0, budget: .init(maximumBytes: 0))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
