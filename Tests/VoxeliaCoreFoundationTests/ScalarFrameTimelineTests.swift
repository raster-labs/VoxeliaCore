// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Voxelia tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("Voxelia tests require Apple Silicon ARM64.")
#endif

import Testing
import VoxeliaImaging

@Suite("Generic bounded frame timelines")
struct ScalarFrameTimelineTests {
    private func budget(frames: Int = 16, entries: Int = 32, bytes: Int = 384) throws -> ScalarFrameTimelineBudget {
        try .init(maximumFrameCount: frames, maximumEntryCount: entries, maximumPayloadBytes: bytes)
    }

    @Test("nonuniform boundaries and reverse-leg offsets follow an independent explicit table")
    func boundaries() throws {
        let timeline = try ScalarFrameTimeline(durations: [10, 20, 40, 80], mode: .bounce, budget: budget())
        let frames = [0, 1, 2, 3, 2, 1]
        let starts: [Double] = [0, 10, 30, 70, 150, 190]
        let durations: [Double] = [10, 20, 40, 80, 40, 20]
        #expect(timeline.entryStarts == starts && timeline.periodDuration == 210 && timeline.payloadBytes == 80)
        for entry in frames.indices {
            for fraction in [0.0, 0.25, 0.75] {
                let offset = starts[entry] + fraction * durations[entry]
                let value = try timeline.position(atPeriodOffset: offset)
                #expect(value.frameIndex == frames[entry] && value.entryIndex == entry)
                #expect(value.withinFrameOffset == fraction * durations[entry] && !value.isCompleted)
                #expect(try timeline.position(atElapsed: offset + 210 * 1_000_000) == value)
            }
        }
        #expect(try timeline.position(atElapsed: 210).frameIndex == 0)
        #expect(try timeline.position(atPeriodOffset: 150.nextDown).frameIndex == 3)
        #expect(try timeline.position(atPeriodOffset: 150).frameIndex == 2)
    }

    @Test("once completion and singleton/two-frame bounce have explicit end semantics")
    func completion() throws {
        let once = try ScalarFrameTimeline(durations: [3, 7], mode: .once, budget: budget())
        for offset in [10.0, 100, Double.greatestFiniteMagnitude] {
            let value = try once.position(atElapsed: offset)
            #expect(value.isCompleted && value.frameIndex == 1 && value.withinFrameOffset == 7)
        }
        for durations in [[5.0], [5.0, 9.0]] {
            let bounce = try ScalarFrameTimeline(durations: durations, mode: .bounce, budget: budget())
            let loop = try ScalarFrameTimeline(durations: durations, mode: .loop, budget: budget())
            for offset in [0.0, 5, 8, 14, 100] {
                #expect(try bounce.position(atElapsed: offset) == loop.position(atElapsed: offset))
            }
        }
        for mode in ScalarFrameTimelineMode.allCases {
            let value = try ScalarFrameTimeline(durations: [2, 3, 5], mode: mode, budget: budget())
            for invalid in [-1.0, .infinity, -.infinity, .nan] {
                #expect(throws: ScalarFrameTimelineRefusal.invalidOffset) { try value.position(atElapsed: invalid) }
            }
            #expect(throws: ScalarFrameTimelineRefusal.invalidOffset) {
                try value.position(atPeriodOffset: value.periodDuration.nextUp)
            }
            if mode != .once {
                #expect(throws: ScalarFrameTimelineRefusal.invalidOffset) {
                    try value.position(atPeriodOffset: value.periodDuration)
                }
            }
        }
    }

    @Test("budgets, nonfinite sums and nonadvancing represented durations refuse without replacement timing")
    func refusals() throws {
        #expect(throws: ScalarFrameTimelineRefusal.invalidBudget) { try budget(frames: 0) }
        #expect(throws: ScalarFrameTimelineRefusal.invalidBudget) { try budget(entries: 0) }
        #expect(throws: ScalarFrameTimelineRefusal.invalidBudget) { try budget(bytes: 0) }
        for durations in [[], [0], [-1], [.infinity], [.nan]] as [[Double]] {
            #expect(throws: ScalarFrameTimelineRefusal.invalidDuration) {
                try ScalarFrameTimeline(durations: durations, mode: .loop, budget: budget())
            }
        }
        for durations in [[Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude], [1, .leastNonzeroMagnitude]] {
            #expect(throws: ScalarFrameTimelineRefusal.unrepresentablePeriod) {
                try ScalarFrameTimeline(durations: durations, mode: .loop, budget: budget())
            }
        }
        let exact = try ScalarFrameTimeline(durations: [1, 2, 3, 4], mode: .bounce,
            budget: budget(frames: 4, entries: 6, bytes: 80))
        #expect(exact.payloadBytes == 80)
        for limit in [try budget(frames: 3), try budget(entries: 5), try budget(bytes: 79)] {
            #expect(throws: ScalarFrameTimelineRefusal.budgetExceeded) {
                try ScalarFrameTimeline(durations: [1, 2, 3, 4], mode: .bounce, budget: limit)
            }
        }
    }

    @Test("identity binds exact order and mode but excludes successful budget ceilings")
    func identity() throws {
        let value = try ScalarFrameTimeline(durations: [1, 2, 3], mode: .bounce, budget: budget())
        let larger = try ScalarFrameTimeline(durations: [1, 2, 3], mode: .bounce,
            budget: budget(frames: 100, entries: 200, bytes: 2_400))
        #expect(value.contentIdentity == larger.contentIdentity && value == larger)
        for changed in [[1.0, 3, 2], [1.0, 2, 3.nextUp]] {
            #expect(try ScalarFrameTimeline(durations: changed, mode: .bounce,
                budget: budget()).contentIdentity != value.contentIdentity)
        }
        #expect(try ScalarFrameTimeline(durations: [1, 2, 3], mode: .loop,
            budget: budget()).contentIdentity != value.contentIdentity)
    }

    @Test("cancelled construction publishes no timeline")
    func cancellation() async throws {
        let pending = Task { @MainActor in
            try ScalarFrameTimeline(durations: [1, 2, 3], mode: .bounce, budget: budget())
        }
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }
}
