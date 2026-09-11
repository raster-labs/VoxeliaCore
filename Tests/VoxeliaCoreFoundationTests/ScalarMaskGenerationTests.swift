// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Bounded original-grid scalar mask generation", .serialized)
struct ScalarMaskGenerationTests {
    @Test("closed threshold preserves the analytical legacy vector and original geometry")
    func threshold() throws {
        let volume = try PH03Fixture.volume(dimensions: .init(x: 2, y: 2, z: 1), values: [50, 150, 250, 0],
            origin: .init(x: 11, y: -7, z: 3), spacing: .init(x: 0.5, y: 2, z: 4))
        let request = try request(volume, .threshold(.init(lowerBound: 100, upperBound: 300)))
        let result = try ScalarMaskGeneration.execute(request, budget: budget(frontier: 0))
        #expect(try result.membership.storage.byte(at: 0) == 0b0110)
        #expect(try result.included.storage.byte(at: 0) == 0b1111)
        #expect(result.membership.geometry == volume.geometry && result.included.geometry == volume.geometry)
        #expect(result.footprint.outputBytes == 2 && result.footprint.workingBytes == 0)
        #expect(result.footprint.maximumSampleCount == 4 && result.footprint.maximumNeighbourVisits == 0)
        #expect(result.requestIdentity == request.contentIdentity)
        #expect(result.membership.selectedVoxelCount == 2 && result.included.selectedVoxelCount == 4)
        let empty = try requestFor(volume, lower: 1000, upper: nil)
        #expect(try ScalarMaskGeneration.execute(empty, budget: budget()).membership.selectedVoxelCount == 0)
    }

    @Test("all binary cubes and seeds agree with an independent transitive-closure oracle")
    func connectivityOracle() throws {
        let interval = try ScalarSelectionInterval(lowerBound: 1, upperBound: nil)
        for bits in 0...255 {
            let values = (0..<8).map { UInt8((bits >> $0) & 1) }
            let volume = try PH03Fixture.volume(dimensions: (2, 2, 2), values: values)
            for connectivity in [VoxelConnectivity.faces, .edges, .full] {
                for seed in 0..<8 {
                    let request = try request(volume, .connectedThreshold(interval,
                        seed: .init(x: seed % 2, y: (seed / 2) % 2, z: seed / 4), connectivity: connectivity))
                    let result = try ScalarMaskGeneration.execute(request, budget: budget())
                    #expect(try result.membership.storage.byte(at: 0)
                        == UInt8(reachable(bits: bits, seed: seed, connectivity: connectivity)))
                    #expect(result.included.selectedVoxelCount == 8)
                }
            }
        }
    }

    @Test("seed tolerance and connected threshold preserve disjoint-blob and seed-outside semantics")
    func connectedVectors() throws {
        let volume = try PH03Fixture.volume(dimensions: (5, 1, 1), values: [100, 101, 0, 101, 100])
        let tolerance = try request(volume, .seedTolerance(1, seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
        let output = try ScalarMaskGeneration.execute(tolerance, budget: budget())
        #expect(try output.membership.storage.byte(at: 0) == 3)
        #expect(output.footprint.maximumSampleCount == 6)
        let window = try ScalarSelectionInterval(lowerBound: 100, upperBound: 101)
        let outside = try request(volume, .connectedThreshold(window,
            seed: .init(x: 2, y: 0, z: 0), connectivity: .full))
        #expect(try ScalarMaskGeneration.execute(outside, budget: budget()).membership.selectedVoxelCount == 0)
    }

    @Test("fixed frontier reuses slots across long regions and refuses branching without a partial result")
    func boundedFrontier() throws {
        let volume = try PH03Fixture.volume(dimensions: (100, 1, 1), values: [UInt8](repeating: 1, count: 100))
        let interval = try ScalarSelectionInterval(lowerBound: 1, upperBound: 1)
        let request = try request(volume, .connectedThreshold(interval,
            seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
        let exact = try budget(voxels: 100, output: 26, working: 21, frontier: 1)
        let result = try ScalarMaskGeneration.execute(request, budget: exact)
        #expect(result.membership.selectedVoxelCount == 100 && result.footprint.frontierCapacity == 1)
        #expect(result.footprint.workingBytes == 21 && result.footprint.maximumNeighbourVisits == 600)
        let cube = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [UInt8](repeating: 1, count: 8))
        let branching = try self.request(cube, .connectedThreshold(interval,
            seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
        #expect(throws: ScalarMaskGenerationError.frontierLimitExceeded) {
            try ScalarMaskGeneration.execute(branching, budget: exact)
        }
        #expect(try ScalarMaskGeneration.execute(branching, budget: budget()).membership.selectedVoxelCount == 8)
    }

    @Test("sampling domain precedes selection and stored exclusion precedes calibration and lookup")
    func valueDomains() throws {
        let raw = try PH03Fixture.volume(dimensions: (4, 1, 1), values: [0, 1, 2, 3],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let volume = try NativeScalarVolume(storage: raw.storage, layout: raw.layout, byteOrder: raw.byteOrder,
            significantBits: raw.significantBits, calibration: .init(slope: -10, intercept: 30),
            polarity: .lowValuesBright, geometry: raw.geometry, sourceIdentity: raw.sourceIdentity,
            storedValueExclusion: raw.storedValueExclusion)
        let selection = ScalarVoxelSelection.threshold(try .init(lowerBound: 10, upperBound: 20))
        let request = try self.request(volume, selection, values: .calibrated)
        let result = try ScalarMaskGeneration.execute(request, budget: budget())
        #expect(try result.membership.storage.byte(at: 0) == 6)
        #expect(try result.included.storage.byte(at: 0) == 14)
        #expect(try ScalarMaskGeneration.execute(self.request(volume, selection, values: .stored),
            budget: budget()).membership.selectedVoxelCount == 0)
        let sampler = try ScalarVolumeSampler(volume: volume)
        for x in 0..<4 {
            #expect(try sampler.sampleVoxel(x: x, y: 0, z: 0, values: .calibrated)
                == sampler.sample(at: .init(x: Double(x), y: 0, z: 0), interpolation: .nearest, values: .calibrated))
        }
    }

    @Test("excluded seed cannot seed a tolerance region; threshold selection keeps exclusion distinct")
    func excludedSeed() throws {
        let volume = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [0, 1, 2],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let request = try request(volume, .seedTolerance(100, seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
        #expect(throws: ScalarMaskGenerationError.excludedSeed) {
            try ScalarMaskGeneration.execute(request, budget: budget())
        }
        let all = try requestFor(volume, lower: nil, upper: nil)
        let result = try ScalarMaskGeneration.execute(all, budget: budget())
        #expect(try result.membership.storage.byte(at: 0) == 6)
        #expect(result.membership.contentIdentity == result.included.contentIdentity)
        #expect(result.membership.fieldIdentity != result.included.fieldIdentity)
    }

    @Test("preflight rejects each ceiling before execution and successful budget choices preserve identities")
    func budgetAndIdentity() throws {
        let volume = try PH03Fixture.volume(dimensions: (8, 1, 1), values: [UInt8](repeating: 1, count: 8))
        let request = try request(volume, .seedTolerance(0, seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
        for denied in try [budget(voxels: 7), budget(output: 1), budget(working: 8, frontier: 1), budget(frontier: 0)] {
            #expect(throws: ScalarMaskGenerationError.budgetExceeded) {
                try ScalarMaskGeneration.preflight(request, budget: denied)
            }
        }
        let exact = try ScalarMaskGeneration.execute(request, budget: budget(voxels: 8, output: 2, working: 9, frontier: 1))
        let generous = try ScalarMaskGeneration.execute(request, budget: budget())
        #expect(exact.membership == generous.membership && exact.included == generous.included)
        for _ in 0..<100 {
            #expect(try ScalarMaskGeneration.execute(request, budget: budget()).membership == exact.membership)
        }
    }

    @Test("invalid parameters, seed bounds, unsupported components and non-finite output refuse")
    func refusals() throws {
        for pair in [(Double.nan, 1.0), (0, Double.infinity), (2, 1)] {
            #expect(throws: ScalarMaskGenerationError.invalidInterval) {
                try ScalarSelectionInterval(lowerBound: pair.0, upperBound: pair.1)
            }
        }
        let volume = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 2])
        for tolerance in [-1.0, .infinity, .nan] {
            #expect(throws: ScalarMaskGenerationError.invalidTolerance) {
                try request(volume, .seedTolerance(tolerance, seed: .init(x: 0, y: 0, z: 0), connectivity: .faces))
            }
        }
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .x, index: 2, upperBound: 2)) {
            try request(volume, .seedTolerance(0, seed: .init(x: 2, y: 0, z: 0), connectivity: .faces))
        }
        let categorical = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [1, 2], interpretation: .label)
        #expect(throws: ImagingContractError.samplingComponentInterpretationUnsupported) {
            try requestFor(categorical, lower: nil, upper: nil)
        }
        #expect(throws: ScalarMaskGenerationError.invalidBudget) { try budget(working: -1) }
        let overflow = try NativeScalarVolume(storage: volume.storage, layout: volume.layout, byteOrder: volume.byteOrder,
            significantBits: volume.significantBits, calibration: .init(slope: .greatestFiniteMagnitude, intercept: 0),
            polarity: volume.polarity, geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
        #expect(throws: ImagingContractError.nonFiniteCalibratedValue) {
            try ScalarMaskGeneration.execute(requestFor(overflow, lower: nil, upper: nil), budget: budget())
        }
    }

    @Test("lookup replaces calibration, combines stored exclusions and binds numerical identity")
    func lookupAndIdentity() throws {
        let raw = try PH03Fixture.volume(dimensions: (4, 1, 1), values: [0, 1, 2, 3],
            storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
        let volume = try NativeScalarVolume(storage: raw.storage, layout: raw.layout, byteOrder: raw.byteOrder,
            significantBits: raw.significantBits, calibration: .init(slope: 10, intercept: 100),
            polarity: raw.polarity, geometry: raw.geometry, sourceIdentity: raw.sourceIdentity,
            storedValueExclusion: raw.storedValueExclusion)
        let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: .init(
            domain: .init("voxelia.tests.mask-domain.v1"), canonicalPayload: [1])), unit: nil, provenance: nil)
        let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .lookupTable(.init(inputOrigin: 0, inputStep: 1, values: [100, 20, 10, 30],
                interpolation: .nearest)), storedValueExclusion: .init(inclusiveLowerBound: 3, upperBound: 3))
        let selection = ScalarVoxelSelection.threshold(try .init(lowerBound: 10, upperBound: 20))
        let mapped = try request(volume, selection, values: .pipeline(pipeline))
        let result = try ScalarMaskGeneration.execute(mapped, budget: budget())
        #expect(try result.membership.storage.byte(at: 0) == 6 && result.included.storage.byte(at: 0) == 6)
        #expect(mapped.contentIdentity != (try request(volume, selection, values: .calibrated)).contentIdentity)
        let field = try ScalarImageField(sourceVolume: volume)
        let derived = try field.deriving(volume, operation: .init(domain: .init("voxelia.tests.derived.v1"),
            canonicalPayload: [1]))
        let other = try ScalarMaskGenerationRequest(field: derived, values: .pipeline(pipeline), selection: selection)
        #expect(other.contentIdentity != mapped.contentIdentity)
        #expect(try ScalarMaskGeneration.execute(other, budget: budget()).membership.contentIdentity
            == result.membership.contentIdentity)
        #expect(try ScalarMaskGeneration.execute(other, budget: budget()).membership.fieldIdentity
            != result.membership.fieldIdentity)
    }

    @Test("cancelled work refuses before publishing any output")
    func cancelled() async throws {
        let volume = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [0, 1])
        let request = try requestFor(volume, lower: nil, upper: nil)
        let budget = try budget()
        let gate = ScalarMaskStartGate()
        let task = Task { await gate.wait(); return try ScalarMaskGeneration.execute(request, budget: budget) }
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("new refusal identities are stable, complete and payload-free")
    func refusalIdentities() {
        let errors: [ScalarMaskGenerationError] = [.invalidInterval, .invalidTolerance, .invalidBudget,
            .budgetExceeded, .frontierLimitExceeded, .excludedSeed]
        #expect(errors.map(ScalarMaskGenerationRefusalRegistry.identity) == ScalarMaskGenerationRefusalRegistry.all)
        #expect(Set(ScalarMaskGenerationRefusalRegistry.all.map(\.code)).count == 6)
    }

    private func request(_ volume: NativeScalarVolume, _ selection: ScalarVoxelSelection,
                         values: ScalarSamplingValues = .calibrated) throws -> ScalarMaskGenerationRequest {
        try .init(field: .init(sourceVolume: volume), values: values, selection: selection)
    }

    private func requestFor(_ volume: NativeScalarVolume, lower: Double?, upper: Double?) throws
        -> ScalarMaskGenerationRequest {
        try request(volume, .threshold(.init(lowerBound: lower, upperBound: upper)))
    }

    private func budget(voxels: Int = 1000, output: Int = 1000, working: Int = 10000, frontier: Int = 100)
        throws -> ScalarMaskGenerationBudget {
        try .init(maximumVoxelCount: voxels, maximumOutputBytes: output,
            maximumWorkingBytes: working, maximumFrontierCount: frontier)
    }

    private func reachable(bits: Int, seed: Int, connectivity: VoxelConnectivity) -> Int {
        var reached = bits & (1 << seed)
        let distanceLimit = connectivity == .faces ? 1 : (connectivity == .edges ? 2 : 3)
        for _ in 0..<8 {
            var next = reached
            for target in 0..<8 where bits & (1 << target) != 0 {
                for source in 0..<8 where reached & (1 << source) != 0 {
                    if (target ^ source).nonzeroBitCount <= distanceLimit { next |= 1 << target }
                }
            }
            reached = next
        }
        return reached
    }
}

private actor ScalarMaskStartGate {
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if ready { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func open() { ready = true; waiter?.resume(); waiter = nil }
}
