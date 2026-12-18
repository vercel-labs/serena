private import SerenaCore
private import Synchronization

/// Single-OS-thread `SerialExecutor` for application, rendering and headless loops.
@safe
package final class DedicatedThreadExecutor: SerialExecutor, Sendable {
  private let queue: DedicatedQueue
  private let worker: NativeWorker

  package init(
    name: String = "serena.render", stackReservation: Int = 0, userInitiated: Bool = false
  ) {
    let queue = DedicatedQueue(name: name)
    guard
      let worker = NativeWorker(
        name: name, stackReservation: stackReservation, userInitiated: userInitiated,
        body: { queue.run(.worker) })
    else {
      preconditionFailure("Failed to spawn dedicated thread '\(name)'")
    }
    self.queue = queue
    self.worker = worker
  }

  deinit { stop() }

  package func enqueue(_ job: consuming ExecutorJob) {
    queue.enqueue(job)
  }

  package func asUnownedSerialExecutor() -> UnownedSerialExecutor {
    unsafe queue.asUnownedSerialExecutor()
  }

  package func checkIsolated() {
    queue.checkIsolated()
  }

  package func isIsolatingCurrentContext() -> Bool? {
    queue.isIsolatingCurrentContext()
  }

  package func isSameExclusiveExecutionContext(other: DedicatedThreadExecutor) -> Bool {
    self === other
  }

  /// True only on the live OS worker, never on the post-shutdown drain.
  package var isCurrentThreadWorker: Bool { queue.isCurrentThreadWorker }

  /// Retained across shutdown. Lock-free once startup completes.
  package var workerThreadID: UInt64 { queue.workerThreadID }

  package static func currentThreadNumericID() -> UInt64 {
    #if os(WASI)
      return 1
    #else
      return NativeWorker.currentThreadID
    #endif
  }

  /// The first caller claims the handle under the queue lock but joins outside it.
  /// A worker stopping itself must be free to return to its batch and drain pending jobs.
  package func stop() {
    switch queue.requestStop() {
    case .join: worker.join()
    case .detach: worker.detach()
    case .wait, .none: break
    }
  }

  internal func debugQueueBufferAddress() -> UInt { queue.debugQueueBufferAddress() }
  internal func debugPendingJobCount() -> Int { queue.debugPendingJobCount() }
}

/// The unowned executor points here, not at the thread owner. Each synchronous run retains
/// this queue through its last job, even if a job drops the last reference to the owner.
@safe
private final class DedicatedQueue: SerialExecutor, @unchecked Sendable {
  enum Runner { case worker, lateDrain }

  private let name: String
  private let publishedID = Atomic<UInt64>(0)
  private let liveWorkerID = Atomic<UInt64>(0)
  private let drainID = Atomic<UInt64>(0)
  private let gate = OSConditionLock()
  // Protected by gate. Only the worker or a single late drain can take a batch.
  private var lifecycle = DedicatedWorkerLifecycle.starting
  private var jobs: [UnownedJob] = []

  init(name: String) {
    self.name = name
    jobs.reserveCapacity(16)
  }

  func enqueue(_ job: consuming ExecutorJob) {
    let unowned = UnownedJob(job)
    let wakeup = gate.withLock {
      jobs.append(unowned)
      let wakeup = lifecycle.enqueue()
      if wakeup == .signalWorker { gate.signal() }
      return wakeup
    }
    if wakeup == .startDrain {
      Task.detached(priority: .utility) { self.run(.lateDrain) }
    }
  }

  func asUnownedSerialExecutor() -> UnownedSerialExecutor {
    unsafe UnownedSerialExecutor(ordinary: self)
  }

  func checkIsolated() {
    precondition(isIsolatingCurrentContext() == true, "Not isolated to '\(name)'")
  }

  func isIsolatingCurrentContext() -> Bool? {
    if isCurrentThreadWorker { return true }
    let id = drainID.load(ordering: .acquiring)
    return id != 0 && NativeWorker.currentThreadID == id
  }

  var isCurrentThreadWorker: Bool {
    let id = liveWorkerID.load(ordering: .acquiring)
    return id != 0 && NativeWorker.currentThreadID == id
  }

  var workerThreadID: UInt64 {
    let id = publishedID.load(ordering: .acquiring)
    if id != 0 { return id }
    return gate.withLock {
      gate.wait { lifecycle.awaitingStartup }
      return publishedID.load(ordering: .acquiring)
    }
  }

  func requestStop() -> DedicatedWorkerLifecycle.StopAction {
    gate.withLock {
      let action = lifecycle.requestStop(fromWorker: isCurrentThreadWorker)
      switch action {
      case .join: gate.broadcast()
      case .wait: gate.wait { !lifecycle.workerFinished }
      case .detach, .none: break
      }
      return action
    }
  }

  func run(_ runner: Runner) {
    defer { withExtendedLifetime(self) {} }
    let executor = unsafe asUnownedSerialExecutor()
    let id = NativeWorker.currentThreadID
    var batch: [UnownedJob] = []
    batch.reserveCapacity(16)

    gate.lock()
    switch runner {
    case .worker:
      publishedID.store(id, ordering: .releasing)
      liveWorkerID.store(id, ordering: .releasing)
      lifecycle.workerStarted()
      gate.broadcast()
    case .lateDrain:
      drainID.store(id, ordering: .releasing)
    }

    while true {
      gate.wait { jobs.isEmpty && lifecycle == .running }
      if jobs.isEmpty { break }
      swap(&batch, &jobs)
      gate.unlock()
      for job in batch {
        unsafe job.runSynchronously(on: executor)
      }
      batch.removeAll(keepingCapacity: true)
      gate.lock()
    }

    // Publish completion atomically with observing the empty queue. A racing enqueue must
    // either join this run or own a new drain, never get stranded between them.
    switch runner {
    case .worker:
      liveWorkerID.store(0, ordering: .releasing)
      lifecycle.workerExited()
      gate.broadcast()
    case .lateDrain:
      drainID.store(0, ordering: .releasing)
      lifecycle.drainFinished()
    }
    gate.unlock()
  }

  func debugQueueBufferAddress() -> UInt {
    gate.withLock { jobs.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) } }
  }

  func debugPendingJobCount() -> Int { gate.withLock { jobs.count } }
}
