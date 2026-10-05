// SPDX-License-Identifier: MIT

import Foundation

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// A host display opportunity bounds the first observation attempt only. It is
/// never presentation evidence. Failure keeps the existing timeout, and every
/// completion/cancellation joins the host's wait before the frame can unwind.
final class MetalPresentationAttemptClock: Sendable {
  private final class State: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    func complete() { lock.withLock { ready = true } }
    func isComplete() -> Bool { lock.withLock { ready } }
  }

  private let state: State
  private let task: Task<Void, Never>

  init(wait: @escaping @MainActor @Sendable () async throws -> Void) {
    let state = State()
    self.state = state
    task = Task {
      do {
        try await wait()
        try Task.checkCancellation()
        state.complete()
      } catch {
        // A missing or cancelled clock never qualifies a presentation attempt.
      }
    }
  }

  var isComplete: Bool { state.isComplete() }

  func finish() async {
    task.cancel()
    await task.value
  }
}
