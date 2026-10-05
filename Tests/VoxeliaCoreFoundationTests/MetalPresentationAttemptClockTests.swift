// SPDX-License-Identifier: MIT

import Testing
@testable import VoxeliaMetal

@Suite("Bounded presentation opportunity lifetime")
struct MetalPresentationAttemptClockTests {
  private enum TestFailure: Error { case unavailable }

  private actor Barrier {
    private var entered = false
    private var released = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    func hold() async {
      entered = true
      for waiter in entryWaiters { waiter.resume() }
      entryWaiters = []
      if !released { await withCheckedContinuation { releaseWaiters.append($0) } }
    }
    func waitUntilEntered() async {
      if !entered { await withCheckedContinuation { entryWaiters.append($0) } }
    }
    func release() {
      released = true
      for waiter in releaseWaiters { waiter.resume() }
      releaseWaiters = []
    }
  }

  private actor Counter {
    var count = 0
    func increment() { count += 1 }
  }

  @Test("only a successful completed host wait advances the opportunity", .timeLimit(.minutes(1)))
  func completion() async throws {
    let barrier = Barrier()
    let clock = MetalPresentationAttemptClock { await barrier.hold() }
    await barrier.waitUntilEntered()
    #expect(!clock.isComplete)
    await barrier.release()
    // This verifies ordering, not wall-clock performance under parallel load.
    // The test's time limit bounds a broken clock; sleep cooperates with that cancellation.
    do {
      while !clock.isComplete { try await Task.sleep(for: .milliseconds(1)) }
    } catch {
      await clock.finish()
      throw error
    }
    #expect(clock.isComplete)
    await clock.finish()
  }

  @Test("a failed host clock cannot shorten observation")
  func failure() async {
    let barrier = Barrier()
    let clock = MetalPresentationAttemptClock {
      await barrier.hold()
      throw TestFailure.unavailable
    }
    await barrier.waitUntilEntered()
    await barrier.release()
    await clock.finish()
    #expect(!clock.isComplete)
  }

  @Test("frame cleanup joins a host callback even when it ignores cancellation")
  func cancellationJoins() async {
    let host = Barrier(), cancelled = Barrier()
    let returned = Counter()
    let clock = MetalPresentationAttemptClock {
      await withTaskCancellationHandler {
        await host.hold()
      } onCancel: {
        Task { await cancelled.release() }
      }
    }
    await host.waitUntilEntered()
    let finishing = Task {
      await clock.finish()
      await returned.increment()
    }
    await cancelled.hold()
    #expect(await returned.count == 0)
    await host.release()
    await finishing.value
    #expect(await returned.count == 1)
    #expect(!clock.isComplete)
  }
}
