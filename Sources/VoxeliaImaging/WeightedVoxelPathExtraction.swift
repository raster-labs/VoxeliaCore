// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

public enum WeightedVoxelPathExtraction {
    public static func preflight(_ request: WeightedVoxelPathRequest, budget: WeightedVoxelPathBudget) throws
        -> WeightedVoxelPathFootprint {
        try Task.checkCancellation()
        let count = request.mask.geometry.dimensions.voxelCount
        let frontier = min(count, budget.maximumFrontierCount)
        let path = min(request.mask.selectedVoxelCount, budget.maximumPathCount)
        let output = try multiply(path, MemoryLayout<VoxelSelectionSeed>.stride)
        let dense = try multiply(count, MemoryLayout<Double>.stride + 2 * MemoryLayout<Int>.stride)
        let working = try add(dense, try multiply(frontier, MemoryLayout<Int>.stride))
        let neighbors = try multiply(count, Int(request.connectivity.rawValue))
        var bits = 0, remaining = frontier
        while remaining > 0 { bits += 1; remaining >>= 1 }
        // At most one push/decrease per directed edge plus the initial push;
        // at most count pops, each with <= two comparisons per heap level.
        let comparisons = try multiply(try add(try add(neighbors, count), 1), 2 * bits + 1)
        guard count <= budget.maximumVoxelCount, output <= budget.maximumOutputBytes,
              working <= budget.maximumWorkingBytes, neighbors <= budget.maximumNeighborCount,
              comparisons <= budget.maximumHeapComparisonCount else { throw WeightedVoxelPathRefusal.budgetExceeded }
        return .init(outputBytes: output, workingBytes: working, frontierCapacity: frontier,
            pathCapacity: path, maximumNeighborCount: neighbors, maximumHeapComparisonCount: comparisons)
    }

    public static func execute(_ request: WeightedVoxelPathRequest, budget: WeightedVoxelPathBudget) throws
        -> WeightedVoxelPath {
        let footprint = try preflight(request, budget: budget)
        var work = WeightedPathWork(request: request, footprint: footprint)
        let indices = try work.execute()
        try Task.checkCancellation()
        return .init(geometry: request.mask.geometry, maskFieldIdentity: request.mask.fieldIdentity,
            distanceFieldIdentity: request.distanceField.requestIdentity, requestIdentity: request.contentIdentity,
            indices: indices, totalCost: work.costs[work.endIndex], footprint: footprint,
            neighborCount: work.neighborCount, heapComparisonCount: work.heapComparisonCount,
            peakFrontierCount: work.peakFrontierCount)
    }

    private static func multiply(_ first: Int, _ second: Int) throws -> Int {
        let result = first.multipliedReportingOverflow(by: second)
        guard !result.overflow else { throw WeightedVoxelPathRefusal.budgetExceeded }
        return result.partialValue
    }

    private static func add(_ first: Int, _ second: Int) throws -> Int {
        let result = first.addingReportingOverflow(second)
        guard !result.overflow else { throw WeightedVoxelPathRefusal.budgetExceeded }
        return result.partialValue
    }
}

/// A fixed indexed heap holds each unsettled voxel at most once. Costs and
/// predecessor/position arrays are never copied into a separate queue object.
private struct WeightedPathWork {
    let request: WeightedVoxelPathRequest
    let footprint: WeightedVoxelPathFootprint
    let size: VolumeDimensions
    let endIndex: Int
    var costs: [Double]
    var predecessors: [Int]
    /// -1 unseen, -2 settled; otherwise an index into heap.
    var positions: [Int]
    var heap: [Int]
    var heapCount = 0
    var peakFrontierCount = 0
    var neighborCount = 0
    var heapComparisonCount = 0

    init(request: WeightedVoxelPathRequest, footprint: WeightedVoxelPathFootprint) {
        self.request = request; self.footprint = footprint
        size = request.mask.geometry.dimensions
        endIndex = (request.end.z * size.y + request.end.y) * size.x + request.end.x
        costs = [Double](repeating: .infinity, count: size.voxelCount)
        predecessors = [Int](repeating: -1, count: size.voxelCount)
        positions = [Int](repeating: -1, count: size.voxelCount)
        heap = [Int](repeating: -1, count: footprint.frontierCapacity)
    }

    mutating func execute() throws -> [VoxelSelectionSeed] {
        var maximumSquared = 0.0
        for index in costs.indices {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            maximumSquared = max(maximumSquared, request.distanceField.squaredDistances[index])
        }
        let maximumRadius = maximumSquared.squareRoot()
        guard maximumRadius.isFinite, maximumRadius > 0 else { throw WeightedVoxelPathRefusal.unrepresentableCost }
        let start = (request.start.z * size.y + request.start.y) * size.x + request.start.x
        costs[start] = 0
        try enqueueOrDecrease(start)
        while heapCount > 0 {
            try Task.checkCancellation()
            let current = try pop()
            if current == endIndex { return try backtrack(from: current, to: start) }
            let point = coordinate(current)
            for dz in -1...1 {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let order = abs(dx) + abs(dy) + abs(dz)
                        guard order > 0, request.connectivity != .faces || order == 1,
                              request.connectivity != .edges || order <= 2 else { continue }
                        try Task.checkCancellation()
                        guard neighborCount < footprint.maximumNeighborCount else {
                            throw WeightedVoxelPathRefusal.budgetExceeded
                        }
                        neighborCount += 1
                        let x = point.x + dx, y = point.y + dy, z = point.z + dz
                        guard x >= 0, x < size.x, y >= 0, y < size.y, z >= 0, z < size.z else { continue }
                        let next = (z * size.y + y) * size.x + x
                        guard positions[next] != -2, try request.mask.contains(x: x, y: y, z: z) else { continue }
                        let edge = try edgeCost(dx: dx, dy: dy, dz: dz, destination: next, maximumRadius: maximumRadius)
                        let candidate = costs[current] + edge
                        guard candidate.isFinite, candidate > costs[current] else {
                            throw WeightedVoxelPathRefusal.unrepresentableCost
                        }
                        if candidate < costs[next] {
                            costs[next] = candidate; predecessors[next] = current
                            try enqueueOrDecrease(next)
                        }
                    }
                }
            }
        }
        throw WeightedVoxelPathRefusal.noPath
    }

    private func edgeCost(dx: Int, dy: Int, dz: Int, destination: Int, maximumRadius: Double) throws -> Double {
        let spacing = request.mask.geometry.spacing
        let x = Double(dx) * spacing.x, y = Double(dy) * spacing.y, z = Double(dz) * spacing.z
        let length = ((x * x + y * y) + z * z).squareRoot()
        let radius = request.distanceField.squaredDistances[destination].squareRoot()
        let penalty = 1 + request.distancePreference * max(0, (maximumRadius - radius) / maximumRadius)
        let edge = length * penalty
        guard edge.isFinite, edge > 0 else { throw WeightedVoxelPathRefusal.unrepresentableCost }
        return edge
    }

    private func coordinate(_ index: Int) -> VoxelSelectionSeed {
        .init(x: index % size.x, y: (index / size.x) % size.y, z: index / (size.x * size.y))
    }

    private func backtrack(from last: Int, to first: Int) throws -> [VoxelSelectionSeed] {
        var count = 1, index = last
        while index != first {
            try Task.checkCancellation()
            guard count < footprint.pathCapacity else { throw WeightedVoxelPathRefusal.pathLimitExceeded }
            index = predecessors[index]
            guard index >= 0 else { throw WeightedVoxelPathRefusal.noPath }
            count += 1
        }
        var output = [VoxelSelectionSeed](repeating: request.start, count: count)
        index = last
        for position in (0..<count).reversed() {
            try Task.checkCancellation()
            output[position] = coordinate(index)
            if position > 0 { index = predecessors[index] }
        }
        return output
    }

    private mutating func precedes(_ first: Int, _ second: Int) throws -> Bool {
        try Task.checkCancellation()
        guard heapComparisonCount < footprint.maximumHeapComparisonCount else {
            throw WeightedVoxelPathRefusal.budgetExceeded
        }
        heapComparisonCount += 1
        return costs[first] < costs[second] || (costs[first] == costs[second] && first < second)
    }

    private mutating func exchange(_ first: Int, _ second: Int) {
        heap.swapAt(first, second)
        positions[heap[first]] = first; positions[heap[second]] = second
    }

    private mutating func enqueueOrDecrease(_ index: Int) throws {
        try Task.checkCancellation()
        var position = positions[index]
        if position == -1 {
            guard heapCount < heap.count else { throw WeightedVoxelPathRefusal.frontierLimitExceeded }
            position = heapCount; heap[position] = index; positions[index] = position
            heapCount += 1; peakFrontierCount = max(peakFrontierCount, heapCount)
        }
        while position > 0 {
            let parent = (position - 1) / 2
            if try !precedes(heap[position], heap[parent]) { break }
            exchange(position, parent); position = parent
        }
    }

    private mutating func pop() throws -> Int {
        let result = heap[0]
        heapCount -= 1; positions[result] = -2
        if heapCount == 0 { return result }
        heap[0] = heap[heapCount]; positions[heap[0]] = 0
        var position = 0
        // A node has a left child iff position < heapCount/2. This avoids
        // overflowing 2*position for a leaf in an admitted large capacity.
        while position < heapCount / 2 {
            try Task.checkCancellation()
            let left = position * 2 + 1, right = left + 1
            var child = left
            if right < heapCount, try precedes(heap[right], heap[left]) { child = right }
            if try !precedes(heap[child], heap[position]) { break }
            exchange(position, child); position = child
        }
        return result
    }
}
