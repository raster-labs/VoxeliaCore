// SPDX-License-Identifier: MIT

import Foundation

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// One drawable's positive callback can wake observation without waiting for
/// the property-poll interval. The signal supplies no substitute evidence.
final class MetalPresentationCallbackSignal: @unchecked Sendable {
  private final class Waiter: @unchecked Sendable {
    private enum Outcome { case signalled, cancelled }
    private let lock = NSLock()
    private var outcome: Outcome?
    private var continuation: CheckedContinuation<Void, any Error>?

    func install(_ continuation: CheckedContinuation<Void, any Error>) {
      let outcome: Outcome? = lock.withLock {
        if let outcome = self.outcome { return outcome }
        self.continuation = continuation
        return nil
      }
      if let outcome { resume(continuation, outcome: outcome) }
    }

    func signal() { complete(.signalled) }
    func cancel() { complete(.cancelled) }

    private func complete(_ outcome: Outcome) {
      let continuation = lock.withLock {
        guard self.outcome == nil else { return nil as CheckedContinuation<Void, any Error>? }
        self.outcome = outcome
        let continuation = self.continuation
        self.continuation = nil
        return continuation
      }
      if let continuation { resume(continuation, outcome: outcome) }
    }

    private func resume(_ continuation: CheckedContinuation<Void, any Error>, outcome: Outcome) {
      switch outcome {
      case .signalled: continuation.resume()
      case .cancelled: continuation.resume(throwing: CancellationError())
      }
    }
  }

  private let lock = NSLock()
  private var seconds: Double?
  private var waiter: Waiter?

  func record(_ seconds: Double) {
    guard seconds.isFinite, seconds > 0 else { return }
    let waiting = lock.withLock {
      if self.seconds == nil { self.seconds = seconds }
      let waiting = waiter
      waiter = nil
      return waiting
    }
    waiting?.signal()
  }

  func recordedValue() -> Double? { lock.withLock { seconds } }
  var pendingWaiterCount: Int { lock.withLock { waiter == nil ? 0 : 1 } }

  func wait(upTo interval: Duration) async throws {
    try await waitForCallbackOrFallback { try await Task.sleep(for: interval) }
  }

  /// Structured children ensure the losing callback wait or fallback is both
  /// cancelled and joined before the executor can release its drawable lease.
  func waitForCallbackOrFallback(_ fallback: @escaping @Sendable () async throws -> Void) async throws {
    try Task.checkCancellation()
    guard recordedValue() == nil else { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { try await self.waitForCallback() }
      group.addTask { try await fallback() }
      defer { group.cancelAll() }
      _ = try await group.next()
    }
    try Task.checkCancellation()
  }

  private func waitForCallback() async throws {
    let waiting = Waiter()
    defer {
      lock.withLock { if waiter === waiting { waiter = nil } }
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let admitted: Bool? = lock.withLock {
          if seconds != nil { return false }
          // The executor serializes observation of one drawable. Refuse an
          // overlapping wait instead of replacing an outstanding continuation.
          guard waiter == nil else { return nil as Bool? }
          waiter = waiting
          return true
        }
        if admitted == false { waiting.signal() }
        if admitted == nil { waiting.cancel() }
        // Cancellation or a callback may precede installation; Waiter retains
        // that terminal outcome and resumes the continuation exactly once.
        waiting.install(continuation)
      }
    } onCancel: {
      waiting.cancel()
    }
    try Task.checkCancellation()
  }
}
