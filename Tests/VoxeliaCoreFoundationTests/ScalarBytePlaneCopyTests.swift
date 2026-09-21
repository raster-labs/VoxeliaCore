// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif
import Testing
import VoxeliaImaging
import VoxeliaStorage

struct ScalarBytePlaneCopyTests {
    @Test("all axes copy exact original planes without changing the source", arguments: [VolumeAxis.x, .y, .z])
    func axes(axis: VolumeAxis) throws {
        let source = try PH03Fixture.volume(dimensions: (2, 3, 4), values: Array(0..<24))
        let copy = ScalarBytePlaneCopy(axis: axis, sourceIndex: 0, destinationIndices: [1, 0, 1])
        let result = try source.copyingPlane(copy, maximumPlanes: 3, maximumVoxelAssignments: 36,
            budget: .init(maximumBytes: 24))
        for z in 0..<4 { for y in 0..<3 { for x in 0..<2 {
            let coordinate = axis == .x ? x : axis == .y ? y : z
            let expectedX = axis == .x && coordinate == 1 ? 0 : x
            let expectedY = axis == .y && coordinate == 1 ? 0 : y
            let expectedZ = axis == .z && coordinate == 1 ? 0 : z
            #expect(try result.storedInteger(x: x, y: y, z: z) == (expectedZ * 3 + expectedY) * 2 + expectedX)
            #expect(try source.storedInteger(x: x, y: y, z: z) == (z * 3 + y) * 2 + x)
        } } }
        #expect(result.geometry == source.geometry && result.layout == source.layout)
        #expect(result.calibration == source.calibration && result.polarity == source.polarity)
        #expect(result.storedValueExclusion == source.storedValueExclusion)
        #expect(try source.copyingPlane(copy, maximumPlanes: 99, maximumVoxelAssignments: 999,
            budget: .init(maximumBytes: 99)) == result)
        let distinctOrder = try source.copyingPlane(.init(axis: axis, sourceIndex: 0, destinationIndices: [0, 1]),
            maximumPlanes: 2, maximumVoxelAssignments: 24, budget: .init(maximumBytes: 24))
        #expect(distinctOrder.contentIdentity == result.contentIdentity)
        #expect(distinctOrder.sourceIdentity != result.sourceIdentity)
        #expect(try source.copyingPlane(.init(axis: axis, sourceIndex: 0, destinationIndices: []),
            maximumPlanes: 0, maximumVoxelAssignments: 0, budget: .init(maximumBytes: 0)) == source)
    }

    @Test("copy limits, invalid axes and every plane boundary refuse")
    func refusals() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 3, 4), values: Array(0..<24))
        func run(_ axis: VolumeAxis = .z, _ start: Int = 0, _ targets: [Int] = [1],
                 planes: Int = 2, work: Int = 12, bytes: Int = 24) throws -> NativeScalarVolume {
            try source.copyingPlane(.init(axis: axis, sourceIndex: start, destinationIndices: targets),
                maximumPlanes: planes, maximumVoxelAssignments: work, budget: .init(maximumBytes: bytes))
        }
        #expect(throws: ScalarBytePlaneCopyError.invalidAxis) { try run(.component) }
        #expect(throws: ScalarBytePlaneCopyError.invalidLimits) { try run(planes: -1) }
        #expect(throws: ScalarBytePlaneCopyError.invalidLimits) { try run(work: -1) }
        #expect(throws: ScalarBytePlaneCopyError.planeLimitExceeded) { try run(planes: 0) }
        #expect(throws: ScalarBytePlaneCopyError.assignmentLimitExceeded) { try run(.z, 0, [1, 1], work: 11) }
        #expect(throws: StorageContractError.budgetExceeded(requested: 24, maximum: 23)) { try run(bytes: 23) }
        for (axis, bound) in [(VolumeAxis.x, 2), (.y, 3), (.z, 4)] {
            for index in [-1, bound, Int.max, Int.min] {
                #expect(throws: ScalarBytePlaneCopyError.planeOutsideGeometry) { try run(axis, index, []) }
                #expect(throws: ScalarBytePlaneCopyError.planeOutsideGeometry) { try run(axis, 0, [index]) }
            }
        }
        #expect(ScalarBytePlaneCopyRefusalRegistry.all.count == 5)
    }

    @Test("cancelled copying cannot publish an empty operation")
    func cancellation() async throws {
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [255])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try source.copyingPlane(.init(axis: .z, sourceIndex: 0, destinationIndices: []),
                maximumPlanes: 0, maximumVoxelAssignments: 0, budget: .init(maximumBytes: 0))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
