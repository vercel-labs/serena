import Testing

@testable import SerenaRuntime

#if os(WASI)
  private let isWASI = true
#else
  private let isWASI = false
#endif

@Suite("Dedicated worker lifecycle")
struct DedicatedThreadExecutorLifecycleTests {
  @Test("Stop before startup still publishes the ID and drains on the worker before handoff")
  func stopBeforeStartup() {
    var lifecycle = DedicatedWorkerLifecycle.starting
    #expect(lifecycle.requestStop(fromWorker: false) == .join)
    #expect(lifecycle.awaitingStartup)
    #expect(lifecycle.requestStop(fromWorker: false) == .wait)
    #expect(lifecycle.enqueue() == .signalWorker)
    lifecycle.workerStarted()
    #expect(!lifecycle.awaitingStartup)
    #expect(lifecycle == .stopping)
    #expect(lifecycle.requestStop(fromWorker: true) == .none)
    #expect(lifecycle.enqueue() == .signalWorker)
    lifecycle.workerExited()
    #expect(lifecycle.workerFinished)
    #expect(lifecycle.requestStop(fromWorker: false) == .none)
  }

  @Test("Self-stop claims the handle once and later stops cannot release an active drain")
  func detachAndDrain() {
    var lifecycle = DedicatedWorkerLifecycle.starting
    lifecycle.workerStarted()
    #expect(lifecycle.requestStop(fromWorker: true) == .detach)
    #expect(lifecycle.requestStop(fromWorker: true) == .none)
    #expect(lifecycle.requestStop(fromWorker: false) == .wait)
    lifecycle.workerExited()
    for _ in 0..<2 {
      #expect(lifecycle.enqueue() == .startDrain)
      #expect(lifecycle.requestStop(fromWorker: false) == .none)
      #expect(lifecycle.workerFinished)
      #expect(lifecycle.enqueue() == .none)
      lifecycle.drainFinished()
    }
  }

  @Test(
    "Immediate stop without a startup handshake retains the OS thread ID",
    .enabled(if: !isWASI)
  )
  func immediateStop() {
    for _ in 0..<16 {
      let executor = DedicatedThreadExecutor(name: "serena.early")
      executor.stop()
      let id = executor.workerThreadID
      #expect(id != 0)
      executor.stop()
      #expect(executor.workerThreadID == id)
      #expect(!executor.isCurrentThreadWorker)
      #expect(executor.isIsolatingCurrentContext() == false)
    }
  }
}
