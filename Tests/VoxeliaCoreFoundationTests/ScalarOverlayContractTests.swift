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
import VoxeliaRendering
import VoxeliaStorage

struct ScalarOverlayContractTests {
    @Test("explicit all-assessed source allocates no mask and preserves support and exclusions")
    func completeAssessment() throws {
        let original = try overlay(excluded: .init(inclusiveLowerBound: 37, upperBound: 37))
        let complete = try RenderScalarOverlay(volume: original.volume, component: 0, assessment: nil,
            mapping: original.mapping, color: original.color, maximumRetainedBytes: 3)
        #expect(complete.retainedPayloadBytes == 3 && complete.assessment == nil)
        #expect(complete.contentIdentity != original.contentIdentity)
        let sampler = try RenderScalarOverlaySampler(overlay: complete)
        #expect(try sampler.sample(atWorldPoint: .init(x: 1, y: 0, z: 0)) == .excluded)
        #expect(try sampler.sample(atWorldPoint: .init(x: 2.5.nextUp, y: 0, z: 0)) == .outsideSource)
        guard case .assessed(let sample) = try sampler.sample(atWorldPoint: .init(x: 2.5, y: 0, z: 0)) else {
            Issue.record("complete source rim lost assessment"); return
        }
        #expect(sample.storedValue == 100)
        #expect(throws: RenderingContractError.volumeMaskBudgetExceeded) {
            try RenderScalarOverlay(volume: original.volume, component: 0, assessment: nil,
                mapping: original.mapping, color: original.color, maximumRetainedBytes: 2)
        }
    }

    @Test("exact nearest values, independent assessment and continuous strength")
    func values() throws {
        let overlay = try overlay()
        let sampler = try RenderScalarOverlaySampler(overlay: overlay)
        for (position, expected) in [(0.0, Int64(0)), (0.5.nextDown, 0), (0.5, 37), (1, 37)] {
            guard case .assessed(let sample) = try sampler.sample(atWorldPoint: .init(x: position, y: 0, z: 0)) else {
                Issue.record("Assessed sample missing"); continue
            }
            #expect(sample.storedValue == expected)
            #expect(abs(sample.appearance.opacity - Double(expected) / 200) < 1e-15)
            #expect(sample.appearance.red == 1 && sample.appearance.green == 0)
        }
        #expect(try sampler.sample(atWorldPoint: .init(x: 2, y: 0, z: 0)) == .unassessed)
        #expect(try sampler.sample(atWorldPoint: .init(x: 2.5, y: 0, z: 0)) == .unassessed)
        #expect(try sampler.sample(atWorldPoint: .init(x: 2.5.nextUp, y: 0, z: 0)) == .outsideSource)
        #expect(overlay.retainedPayloadBytes == 4)
        #expect(try overlay.volume.storage.byte(at: 1) == 37)
    }

    @Test("explicit mapping, coverage and style bind identity; budget does not")
    func identity() throws {
        let original = try overlay()
        #expect(try overlay(budget: 40).contentIdentity == original.contentIdentity)
        #expect(try overlay(maximum: 200).contentIdentity != original.contentIdentity)
        #expect(try overlay(bits: 7).contentIdentity != original.contentIdentity)
        #expect(throws: RenderingContractError.volumeMaskBudgetExceeded) { try overlay(budget: 3) }
        #expect(throws: RenderingContractError.invalidVolumeMasking) { try overlay(budget: -1) }
        let excluded = try RenderScalarOverlaySampler(overlay: overlay(excluded: .init(inclusiveLowerBound: 37, upperBound: 37)))
        #expect(try excluded.sample(atWorldPoint: .init(x: 1, y: 0, z: 0)) == .excluded)
        #expect(throws: ScalarPresentationContractError.invalidOutputRange) {
            try RenderScalarOverlay(volume: original.volume, component: 0, assessment: original.assessment,
                mapping: .init(centre: 50, width: 100, function: .linearExact,
                    outputRange: .init(lowerBound: 0, upperBound: 2)), color: original.color, maximumRetainedBytes: 4)
        }
        let other = try PH03Fixture.volume(dimensions: (1, 3, 1), values: [0, 37, 100])
        #expect(throws: ImagingContractError.maskGeometryMismatch) {
            try RenderScalarOverlay(volume: other, component: 0, assessment: original.assessment,
                mapping: original.mapping, color: original.color, maximumRetainedBytes: 4)
        }
    }

    @Test("cancelled sampling cannot publish an appearance")
    func cancellation() async throws {
        let overlay = try overlay()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try RenderScalarOverlaySampler(overlay: overlay)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let sampler = try RenderScalarOverlaySampler(overlay: overlay)
        let sampling = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try sampler.sample(atWorldPoint: .init(x: 1, y: 0, z: 0))
        }
        await #expect(throws: CancellationError.self) { try await sampling.value }
    }

    private func overlay(bits: UInt8 = 3, maximum: Double = 100, budget: Int = 4,
                         excluded: ScalarStoredValueExclusion = .none) throws -> RenderScalarOverlay {
        let volume = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [0, 37, 100],
            storedValueExclusion: excluded)
        let mask = try BinaryVoxelMask(packedBits: .init(copying: [bits], budget: .init(maximumBytes: 1)),
            geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
        return try .init(volume: volume, component: 0, assessment: mask,
            mapping: .init(centre: maximum / 2, width: maximum, function: .linearExact),
            color: .init(red: 1, green: 0, blue: 0, opacity: 0.5), maximumRetainedBytes: budget)
    }
}
