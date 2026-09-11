// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

/// Fixed-storage FIFO over flat indices. Consuming a candidate clears its bit,
/// so each voxel enters the queue once. The ring reuses popped slots and never
/// grows with the total selected component size. No recursive traversal.
enum ConnectedVoxelSelection {
    static func execute(candidate: inout [UInt8], dimensions: VolumeDimensions,
                        seed: VoxelSelectionSeed, connectivity: VoxelConnectivity,
                        frontierCapacity: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: candidate.count)
        var frontier = Frontier(capacity: frontierCapacity)
        let first = (seed.z * dimensions.y + seed.y) * dimensions.x + seed.x
        if !contains(candidate, first) { return output }
        try enqueue(first, candidate: &candidate, output: &output, frontier: &frontier)
        while let index = frontier.pop() {
            try Task.checkCancellation()
            let x = index % dimensions.x
            let y = (index / dimensions.x) % dimensions.y
            let z = index / (dimensions.x * dimensions.y)
            for dz in -1...1 {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let distance = abs(dx) + abs(dy) + abs(dz)
                        guard distance > 0, connectivity != .faces || distance == 1,
                              connectivity != .edges || distance <= 2 else { continue }
                        let nx = x + dx, ny = y + dy, nz = z + dz
                        guard nx >= 0, nx < dimensions.x, ny >= 0, ny < dimensions.y,
                              nz >= 0, nz < dimensions.z else { continue }
                        let next = (nz * dimensions.y + ny) * dimensions.x + nx
                        if contains(candidate, next) {
                            try enqueue(next, candidate: &candidate, output: &output, frontier: &frontier)
                        }
                    }
                }
            }
        }
        return output
    }

    private static func contains(_ bits: [UInt8], _ index: Int) -> Bool {
        bits[index / 8] & (UInt8(1) << (index % 8)) != 0
    }

    private static func enqueue(_ index: Int, candidate: inout [UInt8],
                                output: inout [UInt8], frontier: inout Frontier) throws {
        try frontier.push(index)
        let bit = UInt8(1) << (index % 8)
        candidate[index / 8] &= ~bit
        output[index / 8] |= bit
    }

    private struct Frontier {
        var indices: [Int]
        var head = 0
        var tail = 0
        var count = 0

        init(capacity: Int) { indices = [Int](repeating: 0, count: capacity) }

        mutating func push(_ index: Int) throws {
            guard count < indices.count else { throw ScalarMaskGenerationError.frontierLimitExceeded }
            indices[tail] = index
            tail = (tail + 1) % indices.count
            count += 1
        }

        mutating func pop() -> Int? {
            guard count > 0 else { return nil }
            let index = indices[head]
            head = (head + 1) % indices.count
            count -= 1
            return index
        }
    }
}
