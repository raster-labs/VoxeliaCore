// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Voxelia client supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("Voxelia client requires Apple Silicon ARM64.")
#endif
import VoxeliaImaging

public func inspectTimeline(durations: [Double], mode: ScalarFrameTimelineMode,
                            budget: ScalarFrameTimelineBudget, offset: Double) throws -> ScalarFrameTimelinePosition {
    let timeline = try ScalarFrameTimeline(durations: durations, mode: mode, budget: budget)
    return try timeline.position(atPeriodOffset: offset)
}
