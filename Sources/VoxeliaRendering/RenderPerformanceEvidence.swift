// SPDX-License-Identifier: MIT

import VoxeliaExecution

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

public struct RenderObservationInstant: Hashable, Comparable, Sendable {
  public let nanoseconds: UInt64

  public init(nanoseconds: UInt64) {
    self.nanoseconds = nanoseconds
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.nanoseconds < rhs.nanoseconds
  }
}

public struct RenderPerformanceSample: Hashable, Sendable {
  public let sessionIdentity: ExecutionSessionIdentity
  public let generation: ExecutionGeneration
  public let submittedInstant: RenderObservationInstant
  public let completedInstant: RenderObservationInstant
  public let presentedInstant: RenderObservationInstant?
  public let executionDuration: RenderPolicyDuration
  public let firstVisibleDuration: RenderPolicyDuration?

  public init(
    sessionIdentity: ExecutionSessionIdentity,
    generation: ExecutionGeneration,
    submittedInstant: RenderObservationInstant,
    completedInstant: RenderObservationInstant,
    presentedInstant: RenderObservationInstant?
  ) throws {
    guard completedInstant > submittedInstant else {
      throw RenderingContractError.invalidPerformanceChronology
    }
    if let presentedInstant, presentedInstant < completedInstant {
      throw RenderingContractError.invalidPerformanceChronology
    }
    self.sessionIdentity = sessionIdentity
    self.generation = generation
    self.submittedInstant = submittedInstant
    self.completedInstant = completedInstant
    self.presentedInstant = presentedInstant
    executionDuration = try RenderPolicyDuration(
      nanoseconds: completedInstant.nanoseconds - submittedInstant.nanoseconds
    )
    if let presentedInstant {
      firstVisibleDuration = try RenderPolicyDuration(
        nanoseconds: presentedInstant.nanoseconds - submittedInstant.nanoseconds
      )
    } else {
      firstVisibleDuration = nil
    }
  }
}

public struct RenderDurationDistribution: Hashable, Sendable {
  public let sampleCount: Int
  public let minimum: RenderPolicyDuration
  public let p50: RenderPolicyDuration
  public let p95: RenderPolicyDuration
  public let p99: RenderPolicyDuration
  public let maximum: RenderPolicyDuration

  public static func analyze(
    _ durations: [RenderPolicyDuration]
  ) throws -> RenderDurationDistribution {
    guard !durations.isEmpty else {
      throw RenderingContractError.insufficientPerformanceSamples(required: 1, observed: 0)
    }
    let sorted = durations.sorted { $0.nanoseconds < $1.nanoseconds }
    return RenderDurationDistribution(
      sampleCount: sorted.count,
      minimum: sorted[0],
      p50: sorted[nearestRankIndex(percent: 50, count: sorted.count)],
      p95: sorted[nearestRankIndex(percent: 95, count: sorted.count)],
      p99: sorted[nearestRankIndex(percent: 99, count: sorted.count)],
      maximum: sorted[sorted.count - 1]
    )
  }

  private static func nearestRankIndex(percent: Int, count: Int) -> Int {
    let quotient = count / 100
    let remainder = count % 100
    let rank = quotient * percent + (remainder * percent + 99) / 100
    return max(0, rank - 1)
  }
}

/// Descriptive production evidence only. Qualification thresholds and verdicts
/// belong to VoxeliaValidation.
public struct RenderPerformanceRun: Hashable, Sendable {
  public let sessionIdentity: ExecutionSessionIdentity
  public let sampleCount: Int
  public let execution: RenderDurationDistribution
  public let firstVisible: RenderDurationDistribution

  public static func analyze(
    _ samples: [RenderPerformanceSample],
    minimumSampleCount: Int
  ) throws -> RenderPerformanceRun {
    guard minimumSampleCount > 0, samples.count >= minimumSampleCount else {
      throw RenderingContractError.insufficientPerformanceSamples(
        required: max(1, minimumSampleCount),
        observed: samples.count
      )
    }
    let first = samples[0]
    guard samples.allSatisfy({ $0.sessionIdentity == first.sessionIdentity }) else {
      throw RenderingContractError.mixedPerformanceRun
    }
    for index in 1..<samples.count {
      guard samples[index].generation > samples[index - 1].generation else {
        throw RenderingContractError.mixedPerformanceRun
      }
    }
    let visible = samples.compactMap(\.firstVisibleDuration)
    guard visible.count == samples.count else {
      throw RenderingContractError.missingPresentedPerformanceSample
    }
    return try RenderPerformanceRun(
      sessionIdentity: first.sessionIdentity,
      sampleCount: samples.count,
      execution: RenderDurationDistribution.analyze(samples.map(\.executionDuration)),
      firstVisible: RenderDurationDistribution.analyze(visible)
    )
  }
}
