// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaStorage

public struct ScalarMaskGenerationFootprint: Hashable, Sendable {
    public let outputBytes: Int
    public let workingBytes: Int
    public let maximumSampleCount: Int
    public let maximumNeighbourVisits: Int
    public let frontierCapacity: Int
}

/// The included mask records where numerical input participated; it does not
/// assign any domain interpretation to non-membership or missing input.
public struct ScalarMaskGenerationResult: Sendable {
    public let membership: BinaryVoxelMask
    public let included: BinaryVoxelMask
    public let requestIdentity: VoxeliaDigest
    public let footprint: ScalarMaskGenerationFootprint
}

public enum ScalarMaskGeneration {
    /// Preflight reads no samples and allocates no voxel buffers. Work is one
    /// full scalar scan (plus a seed read for tolerance) and at most the declared
    /// connectivity times the voxel count. An exhausted frontier refuses without
    /// publishing a partial result. Budgets do not affect output identities.
    public static func preflight(_ request: ScalarMaskGenerationRequest, budget: ScalarMaskGenerationBudget) throws
        -> ScalarMaskGenerationFootprint {
        try Task.checkCancellation()
        let count = request.field.volume.layout.voxelCount
        let bytes = BinaryVoxelMask.packedByteCount(for: request.field.volume.geometry.dimensions)
        let connected = request.selection.connectivity != nil
        let frontier = connected ? min(count, budget.maximumFrontierCount) : 0
        let (queueBytes, queueOverflow) = frontier.multipliedReportingOverflow(by: MemoryLayout<Int>.stride)
        let (working, workingOverflow) = queueBytes.addingReportingOverflow(connected ? bytes : 0)
        let (neighbours, workOverflow) = count.multipliedReportingOverflow(
            by: Int(request.selection.connectivity?.rawValue ?? 0))
        let extraSeed = if case .seedTolerance = request.selection { 1 } else { 0 }
        let (samples, sampleOverflow) = count.addingReportingOverflow(extraSeed)
        guard !queueOverflow, !workingOverflow, !workOverflow, !sampleOverflow,
              count <= budget.maximumVoxelCount, bytes * 2 <= budget.maximumOutputBytes,
              working <= budget.maximumWorkingBytes, !connected || frontier > 0 else {
            throw ScalarMaskGenerationError.budgetExceeded
        }
        return .init(outputBytes: bytes * 2, workingBytes: working,
            maximumSampleCount: samples, maximumNeighbourVisits: neighbours, frontierCapacity: frontier)
    }

    public static func execute(_ request: ScalarMaskGenerationRequest, budget: ScalarMaskGenerationBudget) throws
        -> ScalarMaskGenerationResult {
        let footprint = try preflight(request, budget: budget)
        let sampler = try ScalarVolumeSampler(volume: request.field.volume, component: request.component)
        let seedValue: Double?
        if case .seedTolerance(_, let seed, _) = request.selection {
            guard let sample = try sampler.sampleVoxel(x: seed.x, y: seed.y, z: seed.z, values: request.values) else {
                throw ScalarMaskGenerationError.excludedSeed
            }
            seedValue = sample.value
        } else { seedValue = nil }
        var candidate: [UInt8]
        let included: [UInt8]
        (candidate, included) = try scan(request, sampler: sampler, seedValue: seedValue)
        let membership: [UInt8]
        if let seed = request.selection.seed, let connectivity = request.selection.connectivity {
            membership = try ConnectedVoxelSelection.execute(candidate: &candidate,
                dimensions: request.field.volume.geometry.dimensions, seed: seed,
                connectivity: connectivity, frontierCapacity: footprint.frontierCapacity)
        } else { membership = candidate }
        try Task.checkCancellation()
        return try .init(membership: mask(membership, role: "membership", request: request),
            included: mask(included, role: "included", request: request),
            requestIdentity: request.contentIdentity, footprint: footprint)
    }

    private static func scan(_ request: ScalarMaskGenerationRequest, sampler: ScalarVolumeSampler,
                             seedValue: Double?) throws -> ([UInt8], [UInt8]) {
        let size = request.field.volume.geometry.dimensions
        let bytes = BinaryVoxelMask.packedByteCount(for: size)
        var candidate = [UInt8](repeating: 0, count: bytes)
        var included = [UInt8](repeating: 0, count: bytes)
        for index in 0..<size.voxelCount {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard let sample = try sampler.sampleVoxel(x: index % size.x, y: (index / size.x) % size.y,
                z: index / (size.x * size.y), values: request.values) else { continue }
            let bit = UInt8(1) << (index % 8)
            included[index / 8] |= bit
            let selected: Bool
            switch request.selection {
            case .threshold(let interval), .connectedThreshold(let interval, _, _):
                selected = interval.contains(sample.value)
            case .seedTolerance(let tolerance, _, _):
                guard let seedValue else { throw ScalarMaskGenerationError.excludedSeed }
                selected = abs(sample.value - seedValue) <= tolerance
            }
            if selected { candidate[index / 8] |= bit }
        }
        return (candidate, included)
    }

    private static func mask(_ bytes: [UInt8], role: String, request: ScalarMaskGenerationRequest) throws
        -> BinaryVoxelMask {
        var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.imaging.generated-scalar-mask.v1"))
        encoder.append(request.contentIdentity)
        encoder.append(role)
        return try .init(packedBits: .init(adopting: bytes, budget: .init(maximumBytes: bytes.count)),
            geometry: request.field.volume.geometry,
            sourceIdentity: .init(domain: .init("voxelia.imaging.generated-mask-source.v1"),
                canonicalPayload: encoder.finalize().bytes))
    }
}
