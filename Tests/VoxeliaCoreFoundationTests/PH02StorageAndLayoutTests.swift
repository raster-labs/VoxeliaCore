// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaStorage

@Suite("PH02 immutable byte storage")
struct ImmutableByteStorageTests {
    @Test("caller mutation is isolated and content digest is deterministic")
    func mutationIsolationAndDigest() throws {
        var source: [UInt8] = [0, 1, 2, 255]
        let budget = try ByteStorageBudget(maximumBytes: 4)
        let first = try ImmutableByteStorage(copying: source, budget: budget)
        let second = try ImmutableByteStorage(copying: source, budget: budget)
        source[0] = 99
        #expect(try first.byte(at: 0) == 0)
        #expect(first.contentDigest == second.contentDigest)
    }

    @Test("owned byte buffers can be adopted without an eager copy")
    func ownedBufferAdoption() throws {
        var source: [UInt8] = [10, 20, 30, 40]
        let sourceAddress = unsafe source.withUnsafeBufferPointer {
            Int(bitPattern: $0.baseAddress)
        }
        let adopted = try ImmutableByteStorage(
            adopting: source,
            budget: ByteStorageBudget(maximumBytes: source.count)
        )
        let adoptedAddress = unsafe adopted.withUnsafeBytes {
            Int(bitPattern: $0.baseAddress)
        }

        #expect(adoptedAddress == sourceAddress)
        source[0] = 99
        #expect(try adopted.byte(at: 0) == 10)
        #expect(throws: StorageContractError.budgetExceeded(
            requested: 4,
            maximum: 3
        )) {
            try ImmutableByteStorage(
                adopting: [10, 20, 30, 40],
                budget: ByteStorageBudget(maximumBytes: 3)
            )
        }
    }

    @Test("scoped byte access observes owned storage without a copy and budgets refuse")
    func scopedNoCopyAccessAndBudget() throws {
        let storage = try ImmutableByteStorage(
            copying: [4, 5, 6, 7],
            budget: ByteStorageBudget(maximumBytes: 4)
        )
        let firstAddress = unsafe storage.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        let secondAddress = unsafe storage.withUnsafeBytes { buffer in
            let observed = unsafe Array(buffer)
            #expect(observed == [4, 5, 6, 7])
            return Int(bitPattern: buffer.baseAddress)
        }
        #expect(firstAddress == secondAddress)
        #expect(throws: StorageContractError.budgetExceeded(requested: 4, maximum: 3)) {
            try ImmutableByteStorage(
                copying: [0, 1, 2, 3],
                budget: ByteStorageBudget(maximumBytes: 3)
            )
        }
    }
}

@Suite("PH02 volume layout")
struct VolumeLayoutTests {
    @Test("contiguous strides and byte count are exact")
    func contiguousStrides() throws {
        let dimensions = try VolumeDimensions(x: 4, y: 3, z: 2)
        let layout = try ContiguousVolumeLayout(
            dimensions: dimensions,
            encoding: .unsignedInteger16,
            componentCount: 2
        )
        #expect(layout.componentStrideBytes == 2)
        #expect(layout.xStrideBytes == 4)
        #expect(layout.yStrideBytes == 16)
        #expect(layout.zStrideBytes == 48)
        #expect(layout.byteCount == 96)
        #expect(layout.voxelCount == 24)
    }

    @Test("zero, excessive component counts and overflow refuse")
    func dimensionAndByteCountRefusals() {
        #expect(throws: ImagingContractError.invalidDimension(axis: .x, value: 0)) {
            try VolumeDimensions(x: 0, y: 1, z: 1)
        }
        #expect(throws: ImagingContractError.invalidComponentCount(actual: 5)) {
            try ContiguousVolumeLayout(
                dimensions: VolumeDimensions(x: 1, y: 1, z: 1),
                encoding: .unsignedInteger8,
                componentCount: 5
            )
        }
        #expect(throws: ImagingContractError.invalidComponentCount(actual: -1)) {
            try ContiguousVolumeLayout(
                dimensions: VolumeDimensions(x: 1, y: 1, z: 1),
                encoding: .unsignedInteger8,
                componentCount: -1
            )
        }
        #expect(throws: ImagingContractError.arithmeticOverflow(field: .voxelCount)) {
            try VolumeDimensions(x: Int.max, y: 2, z: 1)
        }
    }
}
