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

struct BinaryMaskPlaneCopyTests {
    @Test("all spatial axes replace both set and clear bits from frozen input", arguments: [VolumeAxis.x, .y, .z])
    func axes(_ axis: VolumeAxis) throws {
        let source = try mask()
        let depth = axis == .x ? 3 : (axis == .y ? 4 : 5)
        let copy = BinaryMaskPlaneCopy(axis: axis, sourceIndex: 1, destinationIndices: [0, depth - 1, 1, 0])
        let result = try source.copyingPlane(copy, maximumPlanes: 4, maximumVoxelAssignments: 80,
                                            budget: .init(maximumBytes: 8))
        #expect(result.geometry == source.geometry)
        for z in 0..<5 { for y in 0..<4 { for x in 0..<3 {
            let coordinate = axis == .x ? x : (axis == .y ? y : z)
            let replaced = [0, depth - 1, 1].contains(coordinate)
            let sx = replaced && axis == .x ? 1 : x
            let sy = replaced && axis == .y ? 1 : y
            let sz = replaced && axis == .z ? 1 : z
            #expect(try result.contains(x: x, y: y, z: z) == member(sx, sy, sz))
            #expect(try source.contains(x: x, y: y, z: z) == member(x, y, z))
        } } }
        #expect(try result.storage.byte(at: 7) & 0xf0 == 0)
        #expect(try source.copyingPlane(copy, maximumPlanes: 100, maximumVoxelAssignments: 1000,
                                        budget: .init(maximumBytes: 100)) == result)
    }

    @Test("no-op identity, ordered provenance and exact preflight limits")
    func limits() throws {
        let source = try mask()
        let empty = BinaryMaskPlaneCopy(axis: .z, sourceIndex: 1, destinationIndices: [])
        #expect(try source.copyingPlane(empty, maximumPlanes: 0, maximumVoxelAssignments: 0,
                                        budget: .init(maximumBytes: 0)) == source)
        let same = BinaryMaskPlaneCopy(axis: .z, sourceIndex: 1, destinationIndices: [1])
        let result = try source.copyingPlane(same, maximumPlanes: 1, maximumVoxelAssignments: 12,
                                            budget: .init(maximumBytes: 8))
        #expect(result.contentIdentity == source.contentIdentity)
        #expect(result.fieldIdentity != source.fieldIdentity)
        #expect(throws: BinaryMaskPlaneCopyError.assignmentLimitExceeded) {
            try source.copyingPlane(same, maximumPlanes: 1, maximumVoxelAssignments: 11,
                                   budget: .init(maximumBytes: 8))
        }
        #expect(throws: BinaryMaskPlaneCopyError.planeLimitExceeded) {
            try source.copyingPlane(same, maximumPlanes: 0, maximumVoxelAssignments: 12,
                                   budget: .init(maximumBytes: 8))
        }
        #expect(throws: BinaryMaskPlaneCopyError.invalidLimits) {
            try source.copyingPlane(empty, maximumPlanes: 0, maximumVoxelAssignments: -1,
                                   budget: .init(maximumBytes: 8))
        }
        #expect(throws: StorageContractError.budgetExceeded(requested: 8, maximum: 7)) {
            try source.copyingPlane(same, maximumPlanes: 1, maximumVoxelAssignments: 12,
                                   budget: .init(maximumBytes: 7))
        }
        for index in [-1, 5, Int.max] {
            for copy in [BinaryMaskPlaneCopy(axis: .z, sourceIndex: index, destinationIndices: [0]),
                         .init(axis: .z, sourceIndex: 0, destinationIndices: [1, index])] {
                #expect(throws: BinaryMaskPlaneCopyError.planeOutsideGeometry) {
                    try source.copyingPlane(copy, maximumPlanes: 2, maximumVoxelAssignments: 24,
                                           budget: .init(maximumBytes: 8))
                }
            }
        }
        #expect(throws: BinaryMaskPlaneCopyError.invalidAxis) {
            try source.copyingPlane(.init(axis: .component, sourceIndex: 0, destinationIndices: []),
                                   maximumPlanes: 0, maximumVoxelAssignments: 0, budget: .init(maximumBytes: 0))
        }
        #expect(BinaryMaskPlaneCopyRefusalRegistry.all.count == 5)
    }

    @Test("a 512-square plane copies without per-voxel edit storage")
    func fullSizePlane() throws {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 512, y: 512, z: 2),
            origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 1, y: 0, z: 0),
            yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 1, y: 1, z: 2))
        var bytes = [UInt8](repeating: 0, count: 65_536)
        bytes[0] = 0x55
        for index in 32_768..<65_536 { bytes[index] = 0xff }
        let source = try BinaryVoxelMask(packedBits: .init(adopting: bytes, budget: .init(maximumBytes: 65_536)),
            geometry: geometry, sourceIdentity: .init(domain: VoxeliaDigestDomain("voxelia.test.plane-copy.v1"),
                                                      canonicalPayload: [2]))
        let request = BinaryMaskPlaneCopy(axis: .z, sourceIndex: 0, destinationIndices: [1])
        let result = try source.copyingPlane(request, maximumPlanes: 1, maximumVoxelAssignments: 262_144,
                                            budget: .init(maximumBytes: 65_536))
        #expect(result.selectedVoxelCount == 8)
        #expect(source.selectedVoxelCount == 262_148)
        #expect(try result.storage.byte(at: 32_768) == 0x55)
        #expect(try result.storage.byte(at: 65_535) == 0)
        #expect(try source.storage.byte(at: 65_535) == 0xff)
    }

    @Test("every two-cube membership pattern agrees with an independent coordinate oracle")
    func exhaustiveCube() throws {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 2, y: 2, z: 2),
            origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 1, y: 0, z: 0),
            yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 1, y: 2, z: 3))
        for pattern in UInt16(0)...255 {
            let source = try BinaryVoxelMask(
                packedBits: .init(adopting: [UInt8(pattern)], budget: .init(maximumBytes: 1)),
                geometry: geometry, sourceIdentity: .init(
                    domain: VoxeliaDigestDomain("voxelia.test.plane-copy.v1"), canonicalPayload: [UInt8(pattern)]))
            for axis in [VolumeAxis.x, .y, .z] {
                for sourceIndex in 0..<2 {
                    let result = try source.copyingPlane(
                        .init(axis: axis, sourceIndex: sourceIndex, destinationIndices: [1 - sourceIndex]),
                        maximumPlanes: 1, maximumVoxelAssignments: 4, budget: .init(maximumBytes: 1))
                    for z in 0..<2 { for y in 0..<2 { for x in 0..<2 {
                        let sx = axis == .x ? sourceIndex : x
                        let sy = axis == .y ? sourceIndex : y
                        let sz = axis == .z ? sourceIndex : z
                        let expected = pattern & (UInt16(1) << (sx + 2 * sy + 4 * sz)) != 0
                        #expect(try result.contains(x: x, y: y, z: z) == expected)
                    } } }
                    #expect(try source.storage.byte(at: 0) == UInt8(pattern))
                }
            }
        }
    }

    @Test("ordered and repeated destinations have distinct provenance but identical membership")
    func orderedProvenance() throws {
        let source = try mask()
        func copy(_ targets: [Int]) throws -> BinaryVoxelMask {
            try source.copyingPlane(.init(axis: .z, sourceIndex: 1, destinationIndices: targets),
                maximumPlanes: 3, maximumVoxelAssignments: 36, budget: .init(maximumBytes: 8))
        }
        let forward = try copy([0, 4])
        let reverse = try copy([4, 0])
        let repeated = try copy([0, 4, 0])
        #expect(forward.contentIdentity == reverse.contentIdentity)
        #expect(forward.contentIdentity == repeated.contentIdentity)
        #expect(forward.fieldIdentity != reverse.fieldIdentity)
        #expect(forward.fieldIdentity != repeated.fieldIdentity)
        #expect(try copy([0, 4]) == forward)
        #expect(throws: BinaryMaskPlaneCopyError.invalidLimits) {
            try source.copyingPlane(.init(axis: .z, sourceIndex: 0, destinationIndices: []),
                maximumPlanes: -1, maximumVoxelAssignments: 0, budget: .init(maximumBytes: 0))
        }
        #expect(throws: BinaryMaskPlaneCopyError.assignmentLimitExceeded) {
            try source.copyingPlane(.init(axis: .z, sourceIndex: 1, destinationIndices: [0, 4, 0]),
                maximumPlanes: 3, maximumVoxelAssignments: 35, budget: .init(maximumBytes: 8))
        }
    }

    @Test("cancelled copy cannot publish even an empty operation")
    func cancellation() async throws {
        let source = try mask()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try source.copyingPlane(.init(axis: .z, sourceIndex: 0, destinationIndices: []),
                                          maximumPlanes: 0, maximumVoxelAssignments: 0,
                                          budget: .init(maximumBytes: 0))
        }
        task.cancel()
        do { _ = try await task.value; Issue.record("cancelled copy published") } catch is CancellationError { }
    }

    private func member(_ x: Int, _ y: Int, _ z: Int) -> Bool { x == 1 || (z == 0 && y == 2) }

    private func mask() throws -> BinaryVoxelMask {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 4, z: 5),
            origin: .init(x: 10, y: -4, z: 8), xDirection: .init(x: 0, y: 1, z: 0),
            yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 2, y: 3, z: 4))
        var bytes = [UInt8](repeating: 0, count: 8)
        for z in 0..<5 { for y in 0..<4 { for x in 0..<3 where member(x, y, z) {
            let index = (z * 4 + y) * 3 + x
            bytes[index / 8] |= UInt8(1) << (index % 8)
        } } }
        return try BinaryVoxelMask(packedBits: .init(adopting: bytes, budget: .init(maximumBytes: 8)),
            geometry: geometry, sourceIdentity: .init(domain: VoxeliaDigestDomain("voxelia.test.plane-copy.v1"),
                                                      canonicalPayload: [1]))
    }
}
