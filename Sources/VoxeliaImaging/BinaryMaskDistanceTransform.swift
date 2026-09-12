// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// Separable lower envelopes with exact integer crossing searches. Each axis
/// performs O(voxelCount * log(axisLength)) predicates using fixed line storage.
/// Carries original background sites through every pass, rather than rounded costs.
public enum BinaryMaskDistanceTransform {
    public static func preflight(_ mask: BinaryVoxelMask, budget: BinaryMaskDistanceBudget) throws
        -> BinaryMaskDistanceFootprint {
        try Task.checkCancellation()
        let size = mask.geometry.dimensions
        let lengths = [size.x, size.y, size.z]
        let longest = max(size.x, max(size.y, size.z))
        let output = try multiply(size.voxelCount, MemoryLayout<Double>.stride + MemoryLayout<Int>.stride)
        let lineBytes = try multiply(longest, 2 * MemoryLayout<Int>.stride)
        let working = try add(lineBytes, SquaredIndexDistanceOrder.maximumScratchBytes)
        var perVoxel = 0
        for length in lengths {
            // Binary search takes at most ceil(log2(length + 1)) comparisons;
            // each envelope site is inserted and removed at most once per line.
            var bits = 0, value = length
            while value > 0 { bits += 1; value >>= 1 }
            perVoxel = try add(perVoxel, try multiply(2, bits))
        }
        let predicates = try multiply(size.voxelCount, perVoxel)
        guard size.voxelCount <= budget.maximumVoxelCount, output <= budget.maximumOutputBytes,
              working <= budget.maximumWorkingBytes, predicates <= budget.maximumPredicateCount else {
            throw BinaryMaskDistanceRefusal.budgetExceeded
        }
        guard mask.selectedVoxelCount < size.voxelCount else { throw BinaryMaskDistanceRefusal.noBackground }
        let spacing = mask.geometry.spacing
        var extentSquared = 0.0
        for (length, scale) in zip(lengths, [spacing.x, spacing.y, spacing.z]) where length > 1 {
            let minimum = scale * scale
            let extent = Double(length - 1) * scale
            guard minimum.isFinite, minimum > 0 else { throw BinaryMaskDistanceRefusal.unrepresentableDistance }
            extentSquared += extent * extent
        }
        guard extentSquared.isFinite else { throw BinaryMaskDistanceRefusal.unrepresentableDistance }
        return .init(outputBytes: output, workingBytes: working, maximumPredicateCount: predicates)
    }

    public static func execute(_ mask: BinaryVoxelMask, budget: BinaryMaskDistanceBudget) throws
        -> BinaryMaskDistanceField {
        let footprint = try preflight(mask, budget: budget)
        var work = DistanceEnvelopeWork(mask: mask, footprint: footprint)
        try work.seed(mask)
        for axis in 0..<3 { try work.transform(axis: axis) }
        let distances = try work.magnitudes()
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.mask-distance.v1"))
        encoder.append(mask.fieldIdentity)
        try Task.checkCancellation()
        return .init(geometry: mask.geometry, maskFieldIdentity: mask.fieldIdentity,
            requestIdentity: encoder.finalize(), squaredDistances: distances,
            nearestBackgroundIndices: work.nearest, footprint: footprint, predicateCount: work.predicateCount)
    }

    private static func multiply(_ first: Int, _ second: Int) throws -> Int {
        let result = first.multipliedReportingOverflow(by: second)
        guard !result.overflow else { throw BinaryMaskDistanceRefusal.budgetExceeded }
        return result.partialValue
    }

    private static func add(_ first: Int, _ second: Int) throws -> Int {
        let result = first.addingReportingOverflow(second)
        guard !result.overflow else { throw BinaryMaskDistanceRefusal.budgetExceeded }
        return result.partialValue
    }
}

private struct DistanceEnvelopeWork {
    let dimensions: SIMD3<Int>
    let scale: SIMD3<Double>
    let footprint: BinaryMaskDistanceFootprint
    var nearest: [Int]
    var sites: [Int]
    var starts: [Int]
    var predicateCount = 0

    init(mask: BinaryVoxelMask, footprint: BinaryMaskDistanceFootprint) {
        let size = mask.geometry.dimensions
        dimensions = .init(size.x, size.y, size.z)
        let spacing = mask.geometry.spacing
        scale = .init(spacing.x, spacing.y, spacing.z)
        self.footprint = footprint
        nearest = [Int](repeating: -1, count: size.voxelCount)
        let longest = max(size.x, max(size.y, size.z))
        sites = [Int](repeating: -1, count: longest)
        starts = [Int](repeating: 0, count: longest)
    }

    mutating func seed(_ mask: BinaryVoxelMask) throws {
        for index in nearest.indices {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            let selected = try mask.storage.byte(at: index / 8) & (UInt8(1) << (index % 8)) != 0
            if !selected { nearest[index] = index }
        }
    }

    mutating func transform(axis: Int) throws {
        let length = dimensions[axis]
        let stride = axis == 0 ? 1 : (axis == 1 ? dimensions.x : dimensions.x * dimensions.y)
        for line in 0..<(nearest.count / length) {
            try Task.checkCancellation()
            let base = (line / stride) * stride * length + line % stride
            let origin = coordinate(base)
            var used = 0
            for position in 0..<length {
                if position.isMultiple(of: 128) { try Task.checkCancellation() }
                let site = nearest[base + position * stride]
                if site >= 0 { try insert(site, used: &used, origin: origin, axis: axis, length: length) }
            }
            if used == 0 { continue }
            var active = 0
            for position in 0..<length {
                if position.isMultiple(of: 1024) { try Task.checkCancellation() }
                if active + 1 < used, starts[active + 1] == position { active += 1 }
                nearest[base + position * stride] = sites[active]
            }
        }
    }

    private mutating func insert(_ site: Int, used: inout Int, origin: SIMD3<Int>, axis: Int, length: Int) throws {
        while used > 0 {
            let first = try firstWinningPosition(site, over: sites[used - 1], origin: origin,
                axis: axis, lower: starts[used - 1], upper: length)
            if first == length { return }
            if first <= starts[used - 1] { used -= 1; continue }
            sites[used] = site; starts[used] = first; used += 1
            return
        }
        sites[0] = site; starts[0] = 0; used = 1
    }

    private mutating func firstWinningPosition(_ site: Int, over previous: Int, origin: SIMD3<Int>,
                                               axis: Int, lower: Int, upper: Int) throws -> Int {
        var low = lower, high = upper
        let first = coordinate(site), second = coordinate(previous)
        while low < high {
            try Task.checkCancellation()
            guard predicateCount < footprint.maximumPredicateCount else {
                throw BinaryMaskDistanceRefusal.budgetExceeded
            }
            predicateCount += 1
            let middle = low + (high - low) / 2
            var point = origin; point[axis] = middle
            if SquaredIndexDistanceOrder.compare(first, second, at: point, scale: scale) < 0 {
                high = middle
            } else { low = middle + 1 }
        }
        return low
    }

    func magnitudes() throws -> [Double] {
        var output = [Double](repeating: 0, count: nearest.count)
        for index in nearest.indices {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard nearest[index] >= 0 else { throw BinaryMaskDistanceRefusal.noBackground }
            let point = coordinate(index), site = coordinate(nearest[index])
            let delta = SIMD3<Double>(Double(point.x - site.x), Double(point.y - site.y), Double(point.z - site.z))
                * scale
            let squared = (delta.x * delta.x + delta.y * delta.y) + delta.z * delta.z
            guard squared.isFinite, squared > 0 || index == nearest[index] else {
                throw BinaryMaskDistanceRefusal.unrepresentableDistance
            }
            output[index] = squared
        }
        return output
    }

    private func coordinate(_ index: Int) -> SIMD3<Int> {
        .init(index % dimensions.x, (index / dimensions.x) % dimensions.y, index / (dimensions.x * dimensions.y))
    }
}
