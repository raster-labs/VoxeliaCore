// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

public enum ScalarFrameTransportRefusal: String, CaseIterable, Error, Sendable {
    case invalidTime = "VOX-IMG-TRANSPORT-001"
    case unrepresentableElapsed = "VOX-IMG-TRANSPORT-002"
    case invalidFrameIndex = "VOX-IMG-TRANSPORT-003"
}

public struct ScalarFrameTransportPosition: Hashable, Sendable {
    public let timelinePosition: ScalarFrameTimelinePosition
    public let isPlaying: Bool
}

/// Generic injected-time playback over an already bounded timeline. Timestamps
/// and durations use the same caller-selected unit. No clock, task, display,
/// source interpretation or timing eligibility belongs to this state machine.
/// Invalid operations throw before changing state. Binary64 precision applies;
/// elapsed time is derived from one anchor, never accumulated scheduler ticks.
public struct ScalarFrameTransport: Hashable, Sendable {
    public let timeline: ScalarFrameTimeline
    private enum State: Hashable, Sendable {
        case stopped(offset: Double)
        case playing(time: Double, offset: Double)
    }
    private var state: State

    /// Strict reconstruction preserves within-frame progress and reverse visits.
    /// The supplied offset starts stopped and grants no source or render authority.
    public init(timeline: ScalarFrameTimeline, stoppedPeriodOffset: Double = 0) throws {
        let position = try timeline.position(atPeriodOffset: stoppedPeriodOffset)
        self.timeline = timeline
        state = .stopped(offset: position.periodOffset)
    }

    public func position(at time: Double) throws -> ScalarFrameTransportPosition {
        guard time.isFinite else { throw ScalarFrameTransportRefusal.invalidTime }
        switch state {
        case .stopped(let offset):
            return .init(timelinePosition: try timeline.position(atPeriodOffset: offset), isPlaying: false)
        case .playing(let anchor, let offset):
            guard time >= anchor else { throw ScalarFrameTransportRefusal.invalidTime }
            let elapsed = time - anchor
            let total = offset + elapsed
            guard elapsed.isFinite, total.isFinite else { throw ScalarFrameTransportRefusal.unrepresentableElapsed }
            let position = try timeline.position(atElapsed: total)
            return .init(timelinePosition: position, isPlaying: !position.isCompleted)
        }
    }

    /// Idempotent during motion. Explicit play after once-completion restarts at
    /// frame zero; a stopped reverse visit resumes on the same timeline entry.
    public mutating func play(at time: Double) throws {
        let current = try position(at: time)
        guard !current.isPlaying else { return }
        state = .playing(time: time,
            offset: current.timelinePosition.isCompleted ? 0 : current.timelinePosition.periodOffset)
    }

    public mutating func pause(at time: Double) throws {
        let current = try position(at: time)
        state = .stopped(offset: current.timelinePosition.periodOffset)
    }

    /// Steps display entries, including the reverse bounce leg, then stops at
    /// the selected entry's start. Once clamps; repeating modes wrap. Every Int
    /// delta is admitted without overflowing entry arithmetic, including Int.min.
    @discardableResult
    public mutating func step(by delta: Int, at time: Double) throws -> ScalarFrameTransportPosition {
        let current = try position(at: time).timelinePosition.entryIndex
        let count = timeline.entryStarts.count
        let target: Int
        if timeline.mode == .once {
            if delta >= 0 { target = current + min(delta, count - 1 - current) }
            else { target = delta <= -current ? 0 : current + delta }
        } else {
            let remainder = delta % count
            if remainder >= 0 {
                let distance = count - current
                target = remainder >= distance ? remainder - distance : current + remainder
            } else {
                let distance = -remainder
                target = distance > current ? count - (distance - current) : current - distance
            }
        }
        state = .stopped(offset: timeline.entryStarts[target])
        return try position(at: time)
    }

    /// A frame seek selects its forward visit and stops. Invalid indices refuse;
    /// any user-facing clamping decision belongs to the caller and must be explicit.
    public mutating func seek(frameIndex: Int) throws {
        guard (0..<timeline.frameCount).contains(frameIndex) else {
            throw ScalarFrameTransportRefusal.invalidFrameIndex
        }
        state = .stopped(offset: timeline.entryStarts[frameIndex])
    }

    /// A stopped position is available after pause or once-completion. This
    /// exposes no clock anchor and never changes observable playback state.
    public func stoppedPeriodOffset(at time: Double) throws -> Double? {
        let current = try position(at: time)
        return current.isPlaying ? nil : current.timelinePosition.periodOffset
    }
}
