// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaStorage supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaStorage requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct ByteStorageBudget: Hashable, Sendable {
    public let maximumBytes: Int

    public init(maximumBytes: Int) throws {
        guard maximumBytes >= 0 else {
            throw StorageContractError.invalidBudget(maximum: maximumBytes)
        }
        self.maximumBytes = maximumBytes
    }
}

public struct ImmutableByteStorage: Hashable, Sendable {
    private let ownedBytes: [UInt8]

    public let contentDigest: VoxeliaDigest

    public init(copying bytes: [UInt8], budget: ByteStorageBudget) throws {
        guard bytes.count <= budget.maximumBytes else {
            throw StorageContractError.budgetExceeded(
                requested: bytes.count,
                maximum: budget.maximumBytes
            )
        }
        ownedBytes = Array(bytes)
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.storage.immutable-bytes.v1")
        )
        encoder.append(bytes: bytes)
        contentDigest = encoder.finalize()
    }

    public var count: Int { ownedBytes.count }

    public func byte(at index: Int) throws -> UInt8 {
        guard (0..<ownedBytes.count).contains(index) else {
            throw StorageContractError.indexOutOfBounds(
                index: index,
                upperBound: ownedBytes.count
            )
        }
        return ownedBytes[index]
    }

    @unsafe
    public borrowing func withUnsafeBytes<Result>(
        _ body: (UnsafeBufferPointer<UInt8>) throws -> Result
    ) rethrows -> Result {
        try unsafe ownedBytes.withUnsafeBufferPointer(body)
    }
}
