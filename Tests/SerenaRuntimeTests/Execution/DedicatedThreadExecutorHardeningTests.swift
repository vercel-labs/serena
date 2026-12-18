import Synchronization
import Testing

@testable import SerenaRuntime

#if os(WASI)
  private let isWASI = true
#else
  private let isWASI = false
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif os(Windows)
  private import WinSDK
#endif

private final class WeakExecutorBox: @unchecked Sendable {
  private let storage = Mutex<WeakHolder>(WeakHolder(value: nil))

  private struct WeakHolder: @unchecked Sendable {
    weak var value: DedicatedThreadExecutor?
  }

  init(_ executor: DedicatedThreadExecutor) {
    storage.withLock { $0.value = executor }
  }

  var isDeallocated: Bool {
    storage.withLock { $0.value == nil }
  }
}

private actor IsolationTestActor {
  nonisolated let executor: DedicatedThreadExecutor
  var counter = 0

  init(executor: DedicatedThreadExecutor) {
    self.executor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func verifyIsolationAndReadName() -> (tid: UInt64, threadName: String) {
    executor.checkIsolated()
    assertIsolated()
    preconditionIsolated()
    let isolatedResult = executor.isIsolatingCurrentContext()
    #expect(isolatedResult == true)
    #expect(executor.isCurrentThreadWorker == true)

    let assumedCount = assumeIsolated { isolated in
      isolated.counter += 1
      return isolated.counter
    }
    #expect(assumedCount == counter)

    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    return (tid, Self.currentThreadName())
  }

  func verifyPostShutdownIsolation() -> Int {
    executor.checkIsolated()
    assertIsolated()
    preconditionIsolated()
    #expect(executor.isIsolatingCurrentContext() == true)
    #expect(executor.isCurrentThreadWorker == false)
    return verifyNonisolatedAssumeIsolated()
  }

  nonisolated func verifyNonisolatedAssumeIsolated() -> Int {
    executor.checkIsolated()
    #expect(executor.isIsolatingCurrentContext() == true)
    return assumeIsolated { isolated in
      isolated.counter += 1
      return isolated.counter
    }
  }

  func increment() -> UInt64 {
    counter += 1
    return DedicatedThreadExecutor.currentThreadNumericID()
  }

  func yieldingIncrement() async -> Int {
    counter += 1
    await Task.yield()
    counter += 1
    return counter
  }

  func currentCount() -> Int {
    counter
  }

  @safe
  private static func currentThreadName() -> String {
    #if canImport(Darwin) || canImport(Musl)
      var buffer = [CChar](repeating: 0, count: 64)
      let status: Int32 = buffer.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else {
          return -1
        }
        return unsafe pthread_getname_np(pthread_self(), base, ptr.count)
      }
      return decodeCStringBuffer(buffer, status: status)
    #elseif canImport(Glibc)
      guard let handle = unsafe dlopen(nil, RTLD_LAZY) else {
        return ""
      }
      defer {
        _ = unsafe dlclose(handle)
      }
      let rawSymbol: UnsafeMutableRawPointer? = "pthread_getname_np".withCString { symbolName in
        unsafe dlsym(handle, symbolName)
      }
      guard let symbol = unsafe rawSymbol else {
        return ""
      }
      typealias PthreadGetNameFn =
        @convention(c) (pthread_t, UnsafeMutablePointer<CChar>, UInt) -> Int32
      let getName = unsafe unsafeBitCast(symbol, to: PthreadGetNameFn.self)
      var buffer = [CChar](repeating: 0, count: 64)
      let status: Int32 = buffer.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else {
          return -1
        }
        return unsafe getName(pthread_self(), base, UInt(ptr.count))
      }
      return decodeCStringBuffer(buffer, status: status)
    #else
      return ""
    #endif
  }

  @safe
  private static func decodeCStringBuffer(_ buffer: [CChar], status: Int32) -> String {
    guard status == 0 else {
      return ""
    }
    return buffer.withUnsafeBufferPointer { ptr in
      guard let base = ptr.baseAddress else {
        return ""
      }
      return unsafe String(cString: base)
    }
  }
}

private final class AtomicFlag: Sendable {
  private let flag = Atomic<Bool>(false)

  var isSet: Bool {
    flag.load(ordering: .acquiring)
  }

  func signal() {
    flag.store(true, ordering: .releasing)
  }
}

@safe
private actor SelfDropExecutorActor {
  private let cachedUnownedExecutor: UnownedSerialExecutor
  private var ownedExecutor: DedicatedThreadExecutor?
  private var completedJobs = 0
  private var observedTIDs: Set<UInt64> = []

  init(executor: DedicatedThreadExecutor) {
    unsafe self.cachedUnownedExecutor = unsafe executor.asUnownedSerialExecutor()
    self.ownedExecutor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe cachedUnownedExecutor
  }

  func dropExecutorAfterPendingReach(
    targetPending: Int,
    weakBox: WeakExecutorBox,
    readyGate: AtomicFlag
  ) -> (deallocatedOnWorker: Bool, tid: UInt64) {
    readyGate.signal()
    // Wait on the dedicated worker thread until sibling jobs are physically queued in the box.
    if let executor = ownedExecutor {
      let deadline = ContinuousClock.now + .seconds(2)
      while executor.debugPendingJobCount() < targetPending && ContinuousClock.now < deadline {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
          var ts = timespec(tv_sec: 0, tv_nsec: 100_000)
          _ = unsafe nanosleep(&ts, nil)
        #elseif os(Windows)
          Sleep(1)
        #endif
      }
      guard executor.debugPendingJobCount() >= targetPending else {
        // Unscheduled siblings can still use cachedUnownedExecutor. Keep their owner alive.
        Issue.record("Timed out waiting for \(targetPending) queued siblings")
        return (false, DedicatedThreadExecutor.currentThreadNumericID())
      }
    }

    // Release the final strong reference to `DedicatedThreadExecutor` ON the worker thread itself
    // while `targetPending` jobs remain queued in the executor's queue.
    ownedExecutor = nil
    let deallocated = weakBox.isDeallocated
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    completedJobs += 1
    observedTIDs.insert(tid)
    return (deallocated, tid)
  }

  func recordRemainingJob() -> UInt64 {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    completedJobs += 1
    observedTIDs.insert(tid)
    return tid
  }
}

@Suite("DedicatedThreadExecutor Hardening", .enabled(if: !isWASI))
struct DedicatedThreadExecutorHardeningTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Self-thread deinit while jobs remain queued executes cleanly without UAF or deadlock")
  func selfThreadDeinitDropSafety() async {
    let siblingJobCount = 12
    for iteration in 0..<8 {
      let (actor, weakBox, expectedTID) = makeSelfDropFixture(iteration: iteration)
      let readyGate = AtomicFlag()

      let dropTask = Task {
        await actor.dropExecutorAfterPendingReach(
          targetPending: siblingJobCount,
          weakBox: weakBox,
          readyGate: readyGate
        )
      }

      // Wait until the drop job is actively executing on the worker thread before queueing siblings
      // so the siblings sit in the queue when `DedicatedThreadExecutor.deinit` fires.
      while !readyGate.isSet {
        await Task.yield()
      }

      var siblingTIDs: Set<UInt64> = []
      await withTaskGroup(of: UInt64.self) { group in
        for _ in 0..<siblingJobCount {
          group.addTask {
            await actor.recordRemainingJob()
          }
        }
        for await tid in group {
          siblingTIDs.insert(tid)
        }
      }

      let dropResult = await dropTask.value
      #expect(dropResult.deallocatedOnWorker == true)
      #expect(dropResult.tid == expectedTID)
      #expect(siblingTIDs == [expectedTID])
    }
  }

  @Test("checkIsolated, isIsolatingCurrentContext, lock-free thread ID, and OS thread name")
  func checkIsolatedAndThreadName() async {
    let executor = DedicatedThreadExecutor(name: "serena.named")
    defer { executor.stop() }

    let workerTID = executor.workerThreadID
    #expect(workerTID != 0)
    #expect(workerTID == executor.workerThreadID)
    #expect(executor.isCurrentThreadWorker == false)
    #expect(executor.isIsolatingCurrentContext() == false)

    let actor = IsolationTestActor(executor: executor)
    let result = await actor.verifyIsolationAndReadName()
    #expect(result.tid == workerTID)

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      #expect(result.threadName == "serena.named")
    #endif

    // Long thread names exceeding Linux's 15-byte limit truncate cleanly without failing.
    let longExecutor = DedicatedThreadExecutor(name: "serena.executor.very.long.thread.name")
    defer { longExecutor.stop() }
    let longActor = IsolationTestActor(executor: longExecutor)
    let longResult = await longActor.verifyIsolationAndReadName()
    #expect(longResult.tid == longExecutor.workerThreadID)
    #if canImport(Darwin)
      #expect(longResult.threadName == "serena.executor.very.long.thread.name")
    #elseif canImport(Glibc) || canImport(Musl)
      #expect(longResult.threadName == "serena.executor")
    #endif

    // RenderActor.shared.renderThreadID is lock-free and consistent with @RenderActor execution.
    let expectedRenderTID = RenderActor.shared.renderThreadID
    #expect(expectedRenderTID != 0)
    #expect(expectedRenderTID == RenderActor.shared.renderThreadID)
    let observedRenderTID = await readRenderActorThreadID()
    #expect(observedRenderTID == expectedRenderTID)
  }

  @Test("Wakeup drain ping-pongs two pre-allocated buffers with zero per-wakeup CoW allocation")
  func zeroAllocWakeupDrain() async {
    let executor = DedicatedThreadExecutor(name: "serena.zeroalloc")
    defer { executor.stop() }

    let actor = IsolationTestActor(executor: executor)
    let workerTID = executor.workerThreadID

    // Warm up two sequential wakeups so both ping-pong buffers are active.
    #expect(await actor.increment() == workerTID)
    #expect(await actor.increment() == workerTID)

    var observedAddresses: Set<UInt> = []
    var previousAddress: UInt = 0
    for _ in 0..<200 {
      #expect(await actor.increment() == workerTID)
      let currentAddress = executor.debugQueueBufferAddress()
      #expect(currentAddress != 0)
      if previousAddress != 0 {
        #expect(currentAddress != previousAddress)
      }
      previousAddress = currentAddress
      observedAddresses.insert(currentAddress)
    }

    // Strict ping-pong between the exact 2 live pre-reserved buffers proves 0 CoW reallocations.
    #expect(observedAddresses.count == 2)
    #expect(await actor.currentCount() == 202)
  }

  @Test("Post-shutdown enqueue is non-blocking, strictly serial, and handles re-entrant hops")
  func postShutdownEnqueueNonBlockingAndSerial() async {
    let executor = DedicatedThreadExecutor(name: "serena.poststop")
    let actor = IsolationTestActor(executor: executor)
    let workerTID = executor.workerThreadID
    #expect(await actor.increment() == workerTID)

    // Fully stop and join the worker thread before post-shutdown enqueues.
    executor.stop()
    #expect(executor.isCurrentThreadWorker == false)
    #expect(executor.isIsolatingCurrentContext() == false)

    // Post-shutdown jobs must pass checkIsolated / assertIsolated / preconditionIsolated /
    // assumeIsolated while keeping isCurrentThreadWorker strictly false.
    let isolatedCount = await actor.verifyPostShutdownIsolation()
    #expect(isolatedCount == 2)
    #expect(executor.isCurrentThreadWorker == false)
    #expect(executor.isIsolatingCurrentContext() == false)

    // 32 concurrent post-shutdown actor calls with yielding re-entrant hops must all complete
    // serially without blocking the caller or losing updates.
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<32 {
        group.addTask {
          _ = await actor.yieldingIncrement()
        }
      }
    }

    #expect(await actor.currentCount() == 2 + 32 * 2)
  }

  private func makeSelfDropFixture(
    iteration: Int
  ) -> (actor: SelfDropExecutorActor, weakBox: WeakExecutorBox, workerTID: UInt64) {
    let executor = DedicatedThreadExecutor(name: "serena.drop.\(iteration)")
    let workerTID = executor.workerThreadID
    let weakBox = WeakExecutorBox(executor)
    let actor = SelfDropExecutorActor(executor: executor)
    return (actor, weakBox, workerTID)
  }

  @RenderActor
  private func readRenderActorThreadID() -> UInt64 {
    DedicatedThreadExecutor.currentThreadNumericID()
  }
}
