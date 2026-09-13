// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarFrameTimelineRefusal: String, CaseIterable, Error, Sendable {
    case invalidBudget = "VOX-IMG-TIME-001"
    case budgetExceeded = "VOX-IMG-TIME-002"
    case invalidDuration = "VOX-IMG-TIME-003"
    case unrepresentablePeriod = "VOX-IMG-TIME-004"
    case invalidOffset = "VOX-IMG-TIME-005"
}

/// Caller-selected limits for two binary64 arrays: the original durations and
/// the period's entry starts. This models payload, not allocator/VM overhead.
public struct ScalarFrameTimelineBudget: Hashable, Sendable {
    public let maximumFrameCount: Int
    public let maximumEntryCount: Int
    public let maximumPayloadBytes: Int

    public init(maximumFrameCount: Int, maximumEntryCount: Int, maximumPayloadBytes: Int) throws {
        guard maximumFrameCount > 0, maximumEntryCount > 0, maximumPayloadBytes > 0 else {
            throw ScalarFrameTimelineRefusal.invalidBudget
        }
        self.maximumFrameCount = maximumFrameCount
        self.maximumEntryCount = maximumEntryCount
        self.maximumPayloadBytes = maximumPayloadBytes
    }
}

public enum ScalarFrameTimelineMode: String, CaseIterable, Hashable, Sendable {
    case once, loop, bounce
}

public struct ScalarFrameTimelinePosition: Hashable, Sendable {
    public let frameIndex: Int
    /// Distinguishes repeated visits to a frame on the reverse bounce leg.
    public let entryIndex: Int
    public let periodOffset: Double
    public let withinFrameOffset: Double
    public let isCompleted: Bool
}

/// Immutable, clock-free frame ordering in caller-selected common time units.
/// Durations are explicit positive finite binary64 values; no default timing,
/// source-format interpretation, playback eligibility or rendering is inferred.
/// Bounce visits 0...n-1 followed by n-2...1; for one/two frames it equals loop.
/// Prefix sums must advance and stay finite, otherwise construction refuses.
public struct ScalarFrameTimeline: Hashable, Sendable {
    public let durations: [Double]
    public let mode: ScalarFrameTimelineMode
    public let entryStarts: [Double]
    public let periodDuration: Double
    public let payloadBytes: Int
    public let contentIdentity: VoxeliaDigest
    public var frameCount: Int { durations.count }

    public init(durations: [Double], mode: ScalarFrameTimelineMode, budget: ScalarFrameTimelineBudget) throws {
        try Task.checkCancellation()
        let count = durations.count
        guard count > 0 else { throw ScalarFrameTimelineRefusal.invalidDuration }
        guard count <= budget.maximumFrameCount else { throw ScalarFrameTimelineRefusal.budgetExceeded }
        let reverseCount = mode == .bounce && count > 2 ? count - 2 : 0
        let (entries, countOverflow) = count.addingReportingOverflow(reverseCount)
        let (elements, elementsOverflow) = count.addingReportingOverflow(entries)
        let (bytes, bytesOverflow) = elements.multipliedReportingOverflow(by: MemoryLayout<Double>.stride)
        guard !countOverflow, !elementsOverflow, !bytesOverflow,
              entries <= budget.maximumEntryCount, bytes <= budget.maximumPayloadBytes else {
            throw ScalarFrameTimelineRefusal.budgetExceeded
        }
        var starts: [Double] = []
        starts.reserveCapacity(entries)
        var sum = 0.0
        for entry in 0..<entries {
            try Task.checkCancellation()
            let index = entry < count ? entry : count - 2 - (entry - count)
            let duration = durations[index]
            guard duration.isFinite, duration > 0 else { throw ScalarFrameTimelineRefusal.invalidDuration }
            let next = sum + duration
            guard next.isFinite, next > sum else { throw ScalarFrameTimelineRefusal.unrepresentablePeriod }
            starts.append(sum)
            sum = next
        }
        var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.imaging.frame-timeline.v1"))
        encoder.append(mode.rawValue)
        encoder.append(UInt64(count))
        for duration in durations {
            try Task.checkCancellation()
            try encoder.append(duration)
        }
        try Task.checkCancellation()
        self.durations = durations; self.mode = mode; entryStarts = starts
        periodDuration = sum; payloadBytes = bytes; contentIdentity = encoder.finalize()
    }

    /// One finite nonnegative elapsed offset; loops fold by remainder without
    /// accumulated clock ticks. This function does not start or resume playback.
    public func position(atElapsed elapsed: Double) throws -> ScalarFrameTimelinePosition {
        guard elapsed.isFinite, elapsed >= 0 else { throw ScalarFrameTimelineRefusal.invalidOffset }
        let offset = mode == .once ? min(elapsed, periodDuration)
            : elapsed.truncatingRemainder(dividingBy: periodDuration)
        return try position(atPeriodOffset: offset)
    }

    /// Strict stopped-position reconstruction. Once permits the completed end;
    /// repeating modes require a canonical offset strictly below the period.
    public func position(atPeriodOffset offset: Double) throws -> ScalarFrameTimelinePosition {
        guard offset.isFinite, offset >= 0,
              mode == .once ? offset <= periodDuration : offset < periodDuration else {
            throw ScalarFrameTimelineRefusal.invalidOffset
        }
        var lower = 0
        var upper = entryStarts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if entryStarts[middle] > offset { upper = middle } else { lower = middle + 1 }
        }
        let entry = max(0, lower - 1)
        let frame = entry < frameCount ? entry : frameCount - 2 - (entry - frameCount)
        return .init(frameIndex: frame, entryIndex: entry, periodOffset: offset == 0 ? 0 : offset,
            withinFrameOffset: min(durations[frame], max(0, offset - entryStarts[entry])),
            isCompleted: mode == .once && offset == periodDuration)
    }
}
