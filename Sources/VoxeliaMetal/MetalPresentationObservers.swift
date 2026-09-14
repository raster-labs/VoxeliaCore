// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaExecution

/// Bounded late-display telemetry ownership. Counts exclude GPU buffers and
/// compositor allocations; a drained observer no longer retains its drawable.
public struct MetalPresentationObserverSnapshot: Hashable, Sendable {
  public let activeCount: Int
  public let capacity: Int
  public let omittedTotal: UInt64
}

actor MetalPresentationObservers {
  private struct Entry {
    let owner: ExecutionSessionIdentity
    let task: Task<Void, Never>
  }
  private let capacity: Int
  private var sequence: UInt64 = 0
  private var omittedTotal: UInt64 = 0
  private var entries: [UInt64: Entry] = [:]

  init(capacity: Int = 64) { self.capacity = max(0, capacity) }

  deinit { for entry in entries.values { entry.task.cancel() } }

  /// Optional telemetry may be omitted when full; never substitute scheduled
  /// time for actual display. No observer is evicted while it owns a drawable.
  func start(owner: ExecutionSessionIdentity, operation: @escaping @Sendable () async -> Void) {
    guard entries.count < capacity, sequence < UInt64.max else {
      if omittedTotal < UInt64.max { omittedTotal += 1 }
      return
    }
    sequence += 1
    let identifier = sequence
    let task = Task { [weak self] in
      if !Task.isCancelled { await operation() }
      await self?.finished(identifier)
    }
    entries[identifier] = Entry(owner: owner, task: task)
  }

  private func finished(_ identifier: UInt64) { entries.removeValue(forKey: identifier) }

  /// Call only after stopping frame admission and draining that owner's work.
  /// A sink is awaited too, so its delivery cannot outlive this drain.
  func drain(owner: ExecutionSessionIdentity? = nil) async {
    let pending = entries.filter { owner == nil || $0.value.owner == owner }
    for entry in pending.values { entry.task.cancel() }
    for (identifier, entry) in pending {
      await entry.task.value
      entries.removeValue(forKey: identifier)
    }
  }

  func snapshot(owner: ExecutionSessionIdentity? = nil) -> MetalPresentationObserverSnapshot {
    .init(activeCount: entries.values.filter { owner == nil || $0.owner == owner }.count,
      capacity: capacity, omittedTotal: omittedTotal)
  }
}

extension MetalVolumeExecutor {
  /// Stop submissions for this identity before draining. Other viewports retain
  /// their independent observers. The executor owns all late-display tasks.
  public func drainPresentationObservations(for sessionIdentity: ExecutionSessionIdentity? = nil) async {
    await presentationObservers.drain(owner: sessionIdentity)
  }

  public func presentationObservationSnapshot(
    for sessionIdentity: ExecutionSessionIdentity? = nil
  ) async -> MetalPresentationObserverSnapshot {
    await presentationObservers.snapshot(owner: sessionIdentity)
  }
}
