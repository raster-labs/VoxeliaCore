// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Voxelia client supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("Voxelia client requires Apple Silicon ARM64.")
#endif
import VoxeliaImaging

public func replayTransport(timeline: ScalarFrameTimeline, offset: Double, time: Double,
                            frame: Int, steps: Int) throws -> ScalarFrameTransportPosition {
    var transport = try ScalarFrameTransport(timeline: timeline, stoppedPeriodOffset: offset)
    try transport.play(at: time)
    try transport.pause(at: time)
    _ = try transport.stoppedPeriodOffset(at: time)
    try transport.seek(frameIndex: frame)
    return try transport.step(by: steps, at: time)
}
