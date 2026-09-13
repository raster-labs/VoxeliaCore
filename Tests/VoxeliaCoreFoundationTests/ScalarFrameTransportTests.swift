// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Voxelia tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("Voxelia tests require Apple Silicon ARM64.")
#endif

import Testing
import VoxeliaImaging

@Suite("Generic injected-time frame transport")
struct ScalarFrameTransportTests {
    private func timeline(_ mode: ScalarFrameTimelineMode = .bounce) throws -> ScalarFrameTimeline {
        try .init(durations: [10, 20, 40, 80], mode: mode,
            budget: .init(maximumFrameCount: 4, maximumEntryCount: 6, maximumPayloadBytes: 80))
    }

    @Test("one anchored clock follows independent nonuniform forward and reverse boundaries")
    func anchoredPlayback() throws {
        var transport = try ScalarFrameTransport(timeline: timeline())
        #expect(try !transport.position(at: 0).isPlaying)
        try transport.play(at: 100)
        let frames = [0, 1, 2, 3, 2, 1, 0]
        let offsets: [Double] = [0, 10, 30, 70, 150, 190, 210]
        let entries = [0, 1, 2, 3, 4, 5, 0]
        for index in offsets.indices {
            let observed = try transport.position(at: 100 + offsets[index])
            #expect(observed.timelinePosition.frameIndex == frames[index])
            #expect(observed.timelinePosition.entryIndex == entries[index] && observed.isPlaying)
        }
        let before = transport
        try transport.play(at: 125)
        #expect(transport == before)
        #expect(try transport.stoppedPeriodOffset(at: 125) == nil)
        #expect(try transport.position(at: 295) == transport.position(at: 295 + 210 * 1_000_000))
    }

    @Test("pause and strict reconstruction preserve within-frame reverse progress without restarting")
    func reverseRestoration() throws {
        var transport = try ScalarFrameTransport(timeline: timeline())
        try transport.play(at: 100)
        try transport.pause(at: 255)
        let stopped = try transport.position(at: 1_000)
        #expect(!stopped.isPlaying && stopped.timelinePosition.entryIndex == 4)
        #expect(stopped.timelinePosition.frameIndex == 2 && stopped.timelinePosition.withinFrameOffset == 5)
        let offset = try #require(try transport.stoppedPeriodOffset(at: 1_000))
        var restored = try ScalarFrameTransport(timeline: timeline(), stoppedPeriodOffset: offset)
        #expect(try restored.position(at: 0) == stopped)
        try restored.play(at: 1_000)
        #expect(try restored.position(at: 1_035).timelinePosition.entryIndex == 5)
        try restored.seek(frameIndex: 2)
        #expect(try restored.position(at: 1_035).timelinePosition.entryIndex == 2)
        #expect(try !restored.position(at: 1_035).isPlaying)
    }

    @Test("once completion stays stopped until explicit replay")
    func completedOnce() throws {
        var transport = try ScalarFrameTransport(timeline: timeline(.once))
        try transport.play(at: 10)
        let completed = try transport.position(at: 160)
        #expect(!completed.isPlaying && completed.timelinePosition.isCompleted)
        #expect(completed.timelinePosition.frameIndex == 3 && completed.timelinePosition.withinFrameOffset == 80)
        #expect(try transport.stoppedPeriodOffset(at: 160) == 150)
        let restored = try ScalarFrameTransport(timeline: timeline(.once), stoppedPeriodOffset: 150)
        #expect(try restored.position(at: 0) == completed)
        try transport.play(at: 200)
        #expect(try transport.position(at: 200).isPlaying)
        #expect(try transport.position(at: 200).timelinePosition.frameIndex == 0)
        try transport.pause(at: 215)
        try transport.play(at: 1_000)
        #expect(try transport.position(at: 1_000).timelinePosition.withinFrameOffset == 5)
    }

    @Test("steps walk timeline entries and all Int deltas remain bounded")
    func entrySteps() throws {
        for mode in ScalarFrameTimelineMode.allCases {
            var transport = try ScalarFrameTransport(timeline: timeline(mode))
            let frames = mode == .bounce ? [0, 1, 2, 3, 2, 1] : [0, 1, 2, 3]
            for step in 1...12 {
                let current = try transport.step(by: 1, at: 0)
                #expect(current.timelinePosition.frameIndex == frames[mode == .once ? min(step, 3) : step % frames.count])
                #expect(!current.isPlaying && current.timelinePosition.withinFrameOffset == 0)
            }
            try transport.seek(frameIndex: 2)
            let positive = try transport.step(by: Int.max, at: 0).timelinePosition.entryIndex
            let expectedPositive = mode == .once ? 3 : (2 + Int.max % frames.count) % frames.count
            #expect(positive == expectedPositive)
            try transport.seek(frameIndex: 2)
            let negative = try transport.step(by: Int.min, at: 0).timelinePosition.entryIndex
            let expectedNegative = mode == .once ? 0 : (2 + Int.min % frames.count + frames.count) % frames.count
            #expect(negative == expectedNegative)
        }
    }

    @Test("invalid clocks, offsets and indices refuse without changing any transport state")
    func refusalAtomicity() throws {
        var transport = try ScalarFrameTransport(timeline: timeline())
        for bad in [-1.0, 210, .infinity, .nan] {
            #expect(throws: (any Error).self) {
                try ScalarFrameTransport(timeline: timeline(), stoppedPeriodOffset: bad)
            }
        }
        try transport.play(at: 100)
        let original = transport
        for bad in [99.0, .infinity, -.infinity, .nan] {
            #expect(throws: ScalarFrameTransportRefusal.invalidTime) { try transport.position(at: bad) }
            #expect(throws: ScalarFrameTransportRefusal.invalidTime) { try transport.play(at: bad) }
            #expect(throws: ScalarFrameTransportRefusal.invalidTime) { try transport.pause(at: bad) }
            #expect(throws: ScalarFrameTransportRefusal.invalidTime) { try transport.step(by: 1, at: bad) }
            #expect(transport == original)
        }
        for bad in [-1, 4, Int.max] {
            #expect(throws: ScalarFrameTransportRefusal.invalidFrameIndex) { try transport.seek(frameIndex: bad) }
            #expect(transport == original)
        }
        var extreme = try ScalarFrameTransport(timeline: timeline())
        try extreme.play(at: -Double.greatestFiniteMagnitude)
        let initial = extreme
        #expect(throws: ScalarFrameTransportRefusal.unrepresentableElapsed) {
            try extreme.pause(at: Double.greatestFiniteMagnitude)
        }
        #expect(extreme == initial)
    }

    @Test("singleton and two-frame repeating transports do not double dwell endpoints")
    func smallSequences() throws {
        for count in [1, 2] {
            let timeline = try ScalarFrameTimeline(durations: Array(repeating: 5, count: count), mode: .bounce,
                budget: .init(maximumFrameCount: count, maximumEntryCount: count, maximumPayloadBytes: count * 16))
            var transport = try ScalarFrameTransport(timeline: timeline)
            try transport.play(at: 0)
            for tick in 0...10 {
                #expect(try transport.position(at: Double(tick * 5)).timelinePosition.frameIndex == tick % count)
            }
            #expect(try transport.step(by: Int.min, at: 0).timelinePosition.frameIndex == 0)
        }
    }
}
