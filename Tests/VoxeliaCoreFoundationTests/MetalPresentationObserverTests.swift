// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaExecution
@testable import VoxeliaMetal

@Suite("Owned and bounded late presentation observers")
struct MetalPresentationObserverTests {
  private actor Barrier {
    private var entered = false
    private var released = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    func block() async {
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

  @Test("capacity is bounded and draining one owner waits for its borrow without cancelling another")
  func boundedOwnerDrain() async throws {
    let observers = MetalPresentationObservers(capacity: 2)
    let first = try owner(1), second = try owner(2)
    let firstBarrier = Barrier(), secondBarrier = Barrier()
    let delivery = Counter(), drained = Counter()
    await observers.start(owner: first) {
      await MetalVolumeExecutor.pollOnGlass(readCallback: { nil },
        readProperty: { await firstBarrier.block(); return 1 },
        onGlass: { _ in await delivery.increment() })
    }
    await observers.start(owner: second) {
      await MetalVolumeExecutor.pollOnGlass(readCallback: { nil },
        readProperty: { await secondBarrier.block(); return 2 },
        onGlass: { _ in await delivery.increment() })
    }
    await firstBarrier.waitUntilEntered()
    await secondBarrier.waitUntilEntered()
    await observers.start(owner: first) { await delivery.increment() }
    #expect(await observers.snapshot().activeCount == 2)
    #expect(await observers.snapshot().omittedTotal == 1)
    let closing = Task {
      await observers.drain(owner: first)
      await drained.increment()
    }
    // The source of the property value deliberately ignores cancellation.
    // Drain must await its return and then suppress delivery of that value.
    for _ in 0..<20 { await Task.yield() }
    #expect(await drained.count == 0)
    await firstBarrier.release()
    await closing.value
    #expect(await delivery.count == 0)
    #expect(await observers.snapshot(owner: first).activeCount == 0)
    #expect(await observers.snapshot(owner: second).activeCount == 1)
    await secondBarrier.release()
    for _ in 0..<1_000 where await delivery.count == 0 { await Task.yield() }
    #expect(await delivery.count == 1)
    await observers.drain()
    #expect(await observers.snapshot().activeCount == 0)
  }

  @Test("drain includes asynchronous sink completion")
  func sinkDrain() async throws {
    let observers = MetalPresentationObservers()
    let barrier = Barrier(), completed = Counter()
    await observers.start(owner: try owner(3)) {
      await MetalVolumeExecutor.pollOnGlass(readCallback: { 1.25 }, readProperty: { 0 },
        onGlass: { _ in await barrier.block(); await completed.increment() })
    }
    await barrier.waitUntilEntered()
    let closing = Task { await observers.drain() }
    for _ in 0..<20 { await Task.yield() }
    #expect(await observers.snapshot().activeCount == 1)
    #expect(await completed.count == 0)
    await barrier.release()
    await closing.value
    #expect(await completed.count == 1)
    #expect(await observers.snapshot().activeCount == 0)
  }

  @Test("cancellation ends the polling delay without exhausting retry count")
  func cancellationStopsPoll() async throws {
    let observer = MetalVolumeExecutor.observeOnGlass(readCallback: { nil }, readProperty: { 0 },
      onGlass: { _ in Issue.record("a zero drawable timestamp was delivered") },
      attempts: 1_000_000, interval: .seconds(10))
    observer.cancel()
    await observer.value
  }

  private func owner(_ byte: UInt8) throws -> ExecutionSessionIdentity {
    try .init(opaqueIdentity: .init(domain: .init("voxelia.tests.observer-owner.v1"), canonicalPayload: [byte]))
  }
}
