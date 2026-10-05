// SPDX-License-Identifier: MIT

import Testing
@testable import VoxeliaMetal

@Suite("Positive presentation callback wakes remain bounded", .timeLimit(.minutes(1)))
struct MetalPresentationCallbackSignalTests {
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

  @Test("a callback preceding the wait needs no fallback and retains its first positive timestamp")
  func callbackBeforeWait() async throws {
    let signal = MetalPresentationCallbackSignal()
    signal.record(2.5)
    signal.record(3.5)
    try await signal.waitForCallbackOrFallback { Issue.record("An already positive callback started a timer") }
    #expect(signal.recordedValue() == 2.5)
    #expect(signal.pendingWaiterCount == 0)
  }

  @Test("a callback wakes a pending wait and joins cancellation of the fallback")
  func callbackDuringWaitJoinsFallback() async throws {
    let signal = MetalPresentationCallbackSignal()
    let timer = Barrier(), cancelled = Barrier(), finished = Counter()
    let task = Task {
      try await signal.waitForCallbackOrFallback {
        await withTaskCancellationHandler {
          await timer.hold()
        } onCancel: {
          Task { await cancelled.release() }
        }
      }
      await finished.increment()
    }
    await timer.waitUntilEntered()
    try await waitForWaiter(signal)
    signal.record(4.5)
    await cancelled.hold()
    #expect(await finished.count == 0)
    #expect(signal.pendingWaiterCount == 0)
    await timer.release()
    try await task.value
    #expect(await finished.count == 1)
    #expect(signal.recordedValue() == 4.5)
  }

  @Test("zero and invalid callbacks cannot wake a wait or become evidence")
  func invalidCallbacks() async throws {
    let signal = MetalPresentationCallbackSignal()
    let task = Task { try await signal.wait(upTo: .seconds(3_600)) }
    try await waitForWaiter(signal)
    for seconds in [0.0, -1, .nan, .infinity, -.infinity] {
      signal.record(seconds)
      #expect(signal.recordedValue() == nil)
      #expect(signal.pendingWaiterCount == 1)
    }
    signal.record(5.5)
    try await task.value
    #expect(signal.recordedValue() == 5.5)
    #expect(signal.pendingWaiterCount == 0)
  }

  @Test("fallback expiry removes the losing waiter without inventing presentation")
  func fallbackExpiry() async throws {
    let signal = MetalPresentationCallbackSignal()
    for _ in 0..<32 {
      try await signal.wait(upTo: .zero)
      #expect(signal.pendingWaiterCount == 0)
      #expect(signal.recordedValue() == nil)
    }
    signal.record(6.5)
    try await signal.wait(upTo: .seconds(3_600))
    #expect(signal.pendingWaiterCount == 0)
  }

  @Test("cancellation removes a registered waiter and permits a subsequent observation")
  func cancellationDuringWait() async throws {
    let signal = MetalPresentationCallbackSignal()
    let task = Task { try await signal.wait(upTo: .seconds(3_600)) }
    try await waitForWaiter(signal)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(signal.pendingWaiterCount == 0)
    #expect(signal.recordedValue() == nil)
    signal.record(7.5)
    try await signal.wait(upTo: .seconds(3_600))
  }

  @Test("cancellation before registration and racing registration leaves no waiter")
  func earlyCancellation() async {
    for preCancelled in [false, true] {
      for _ in 0..<32 {
        let signal = MetalPresentationCallbackSignal()
        let task = Task {
          if preCancelled { unsafe withUnsafeCurrentTask { unsafe $0?.cancel() } }
          try await signal.wait(upTo: .seconds(3_600))
        }
        if !preCancelled { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(signal.pendingWaiterCount == 0)
        #expect(signal.recordedValue() == nil)
      }
    }
  }

  @Test("cancellation never consumes a positive timestamp already recorded")
  func cancellationRetainsEvidence() async throws {
    let signal = MetalPresentationCallbackSignal()
    signal.record(9.5)
    let task = Task {
      unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
      try await signal.wait(upTo: .seconds(3_600))
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(signal.recordedValue() == 9.5)
    #expect(signal.pendingWaiterCount == 0)
    try await signal.wait(upTo: .seconds(3_600))
    #expect(signal.recordedValue() == 9.5)
  }

  @Test("an overlapping wait cannot replace the current drawable waiter")
  func boundedWaiter() async throws {
    let signal = MetalPresentationCallbackSignal()
    let first = Task { try await signal.wait(upTo: .seconds(3_600)) }
    try await waitForWaiter(signal)
    await #expect(throws: CancellationError.self) { try await signal.wait(upTo: .seconds(3_600)) }
    #expect(signal.pendingWaiterCount == 1)
    signal.record(8.5)
    try await first.value
    #expect(signal.pendingWaiterCount == 0)
  }

  private func waitForWaiter(_ signal: MetalPresentationCallbackSignal) async throws {
    while signal.pendingWaiterCount == 0 { try await Task.sleep(for: .milliseconds(1)) }
  }
}
