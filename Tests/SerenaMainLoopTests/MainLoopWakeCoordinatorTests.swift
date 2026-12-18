import SerenaCore
import SerenaHostSPI
import SerenaMainLoop
import Synchronization
import Testing

#if os(WASI)
  private let isWASI = true
#else
  private let isWASI = false
#endif

private final class FakeWakeScheduler: Sendable {
  private let blocks = Mutex<[@Sendable () -> Void]>([])

  func enqueue(_ block: @escaping @Sendable () -> Void) {
    blocks.withLock { $0.append(block) }
  }

  var pendingCount: Int {
    blocks.withLock { $0.count }
  }

  @discardableResult
  func runNext() -> Bool {
    let next: (@Sendable () -> Void)? = blocks.withLock { queue in
      guard !queue.isEmpty else { return nil }
      return queue.removeFirst()
    }
    guard let next else { return false }
    next()
    return true
  }

  @discardableResult
  func drainAll() -> Int {
    var ran = 0
    while runNext() {
      ran += 1
    }
    return ran
  }
}

@Suite("MainLoopWakeCoordinator")
struct MainLoopWakeCoordinatorTests {
  @Test("Multiple signals coalesce into one scheduled wake block and OR durable reasons")
  func coalescesSignalsIntoSingleWakeBlock() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    coordinator.signal(.command)
    coordinator.signal(.synthetic)
    coordinator.signal(.display)
    coordinator.wake()

    #expect(scheduler.pendingCount == 1)
    #expect(coordinator.scheduledBlockCount == 1)
    #expect(coordinator.deliveredBlockCount == 0)
    #expect(coordinator.coalescedSignalCount == 3)
    #expect(coordinator.isNotificationScheduled)
    #expect(coordinator.peekReasons() == [.command, .synthetic, .display, .general])

    #expect(scheduler.runNext())
    #expect(coordinator.deliveredBlockCount == 1)
    #expect(!coordinator.isNotificationScheduled)
    #expect(coordinator.peekReasons() == [.command, .synthetic, .display, .general])

    coordinator.signal(.stop)
    #expect(scheduler.pendingCount == 1)
    #expect(coordinator.scheduledBlockCount == 2)
    #expect(coordinator.coalescedSignalCount == 3)
    #expect(coordinator.consumeReasons() == [.command, .synthetic, .display, .general, .stop])
    #expect(coordinator.peekReasons().isEmpty)
  }

  @Test("Empty signal advances epoch, schedules wake block, and causes shouldSkipSleep")
  func emptyReasonSignalStillAdvancesEpoch() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    let before = coordinator.captureEpochAndConsumeReasons()
    coordinator.signal([])

    #expect(coordinator.currentEpoch == before.epoch &+ 1)
    #expect(coordinator.peekReasons().isEmpty)
    #expect(coordinator.scheduledBlockCount == 1)
    #expect(coordinator.shouldSkipSleep(since: before.epoch))
    #expect(scheduler.drainAll() == 1)
    #expect(coordinator.deliveredBlockCount == 1)
    #expect(coordinator.shouldSkipSleep(since: before.epoch))
  }

  @Test("recordInlineSignal updates epoch and reasons without scheduling a wake block")
  func inlineSignalSkipsWakeBlockScheduling() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    let before = coordinator.captureEpochAndConsumeReasons()
    coordinator.recordInlineSignal(.display)

    #expect(scheduler.pendingCount == 0)
    #expect(coordinator.scheduledBlockCount == 0)
    #expect(!coordinator.isNotificationScheduled)
    #expect(coordinator.currentEpoch == before.epoch &+ 1)
    #expect(coordinator.shouldSkipSleep(since: before.epoch))
    #expect(coordinator.consumeReasons() == [.display])

    // Inline signal after invalidation is a no-op.
    let epochBeforeInvalidate = coordinator.currentEpoch
    coordinator.invalidate()
    coordinator.recordInlineSignal(.retirement)
    #expect(coordinator.currentEpoch == epochBeforeInvalidate)
    #expect(coordinator.peekReasons().isEmpty)
  }

  @Test("Producer race before vs after captureEpochAndConsumeReasons never loses a wake")
  func producerRaceBeforeAndAfterCapture() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    coordinator.signal(.command)
    let firstCapture = coordinator.captureEpochAndConsumeReasons()
    #expect(firstCapture.reasons == [.command])
    #expect(!coordinator.shouldSkipSleep(since: firstCapture.epoch))
    #expect(coordinator.peekReasons().isEmpty)

    coordinator.signal(.synthetic)
    #expect(coordinator.shouldSkipSleep(since: firstCapture.epoch))
    #expect(coordinator.peekReasons() == [.synthetic])

    let secondCapture = coordinator.captureEpochAndConsumeReasons()
    #expect(secondCapture.epoch != firstCapture.epoch)
    #expect(secondCapture.reasons == [.synthetic])
    #expect(!coordinator.shouldSkipSleep(since: secondCapture.epoch))
  }

  @Test("Nested callback running the wake block leaves epoch change and reasons durable")
  func nestedCallbackRunningWakeBlockStillSkipsSleep() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    let captured = coordinator.captureEpochAndConsumeReasons()
    coordinator.signal(.provider)
    #expect(scheduler.drainAll() == 1)
    #expect(!coordinator.isNotificationScheduled)
    #expect(coordinator.deliveredBlockCount == 1)

    #expect(coordinator.shouldSkipSleep(since: captured.epoch))
    #expect(coordinator.peekReasons() == [.provider])
    #expect(coordinator.consumeReasons() == [.provider])
    #expect(coordinator.shouldSkipSleep(since: captured.epoch))
  }

  @Test("Epoch rolls over cleanly from UInt64.max to zero without trapping")
  func epochRolloverWrapsCleanly() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator(initialEpoch: .max) { block in
      scheduler.enqueue(block)
    }

    let before = coordinator.captureEpochAndConsumeReasons()
    #expect(before.epoch == .max)
    coordinator.signal(.command)
    #expect(coordinator.currentEpoch == 0)
    #expect(coordinator.shouldSkipSleep(since: before.epoch))

    let after = coordinator.captureEpochAndConsumeReasons()
    #expect(after.epoch == 0)
    #expect(after.reasons == [.command])
    #expect(!coordinator.shouldSkipSleep(since: after.epoch))
  }

  @Test("invalidate bumps generation so late and racing wake blocks become no-ops")
  func invalidateTurnsLateAndRacingBlocksIntoNoOps() {
    let coordinatorBox = Mutex<MainLoopWakeCoordinator?>(nil)
    let scheduler = FakeWakeScheduler()
    let invalidateInScheduler = Atomic<Bool>(false)

    let coordinator = MainLoopWakeCoordinator { block in
      if invalidateInScheduler.load(ordering: .acquiring) {
        // Simulate invalidate() winning the race after signal() releases its lock.
        coordinatorBox.withLock { $0 }?.invalidate()
      }
      scheduler.enqueue(block)
    }
    coordinatorBox.withLock { $0 = coordinator }

    // Race invalidate() inside scheduleWakeBlock before the queued block executes.
    invalidateInScheduler.store(true, ordering: .releasing)
    coordinator.signal(.stop)
    coordinator.invalidate()
    #expect(coordinator.isInvalidated)
    #expect(!coordinator.isNotificationScheduled)
    #expect(scheduler.drainAll() == 1)
    #expect(coordinator.deliveredBlockCount == 0)

    coordinator.signal(.command)
    #expect(scheduler.pendingCount == 0)
    #expect(coordinator.scheduledBlockCount == 1)
  }

  @Test("Duplicate execution of a stale wake block cannot corrupt a newer scheduled block")
  func duplicateExecutionOfStaleBlockIsIgnored() {
    let capturedBlocks = Mutex<[@Sendable () -> Void]>([])
    let coordinator = MainLoopWakeCoordinator { block in
      capturedBlocks.withLock { $0.append(block) }
    }

    coordinator.signal(.command)
    let firstBlock = capturedBlocks.withLock { $0[0] }
    firstBlock()
    #expect(coordinator.deliveredBlockCount == 1)

    coordinator.signal(.synthetic)
    #expect(coordinator.isNotificationScheduled)
    #expect(coordinator.scheduledBlockCount == 2)

    firstBlock()
    #expect(coordinator.isNotificationScheduled)
    #expect(coordinator.deliveredBlockCount == 1)

    let secondBlock = capturedBlocks.withLock { $0[1] }
    secondBlock()
    #expect(!coordinator.isNotificationScheduled)
    #expect(coordinator.deliveredBlockCount == 2)
  }

  @Test("No locks are held while invoking scheduleWakeBlock, including reentrant signal")
  func zeroLocksHeldDuringScheduleWakeBlock() {
    let coordinatorBox = Mutex<MainLoopWakeCoordinator?>(nil)
    let reentrantChecksPassed = Atomic<Bool>(false)
    let depth = Atomic<Int>(0)

    let coordinator = MainLoopWakeCoordinator { block in
      let currentDepth = depth.add(1, ordering: .acquiringAndReleasing).newValue
      guard let coord = coordinatorBox.withLock({ $0 }) else { return }
      let seenReasons = coord.peekReasons()
      let skip = coord.shouldSkipSleep(since: 0)
      block()
      let afterDeliveryScheduled = coord.isNotificationScheduled
      if currentDepth == 1 {
        // Reentrantly invoke signal() from inside scheduleWakeBlock after block delivery.
        coord.signal(.synthetic)
        reentrantChecksPassed.store(
          seenReasons == [.command] && skip && !afterDeliveryScheduled,
          ordering: .releasing
        )
      }
    }
    coordinatorBox.withLock { $0 = coordinator }

    coordinator.signal(.command)
    let passed = reentrantChecksPassed.load(ordering: .acquiring)
    #expect(passed)
    #expect(coordinator.scheduledBlockCount == 2)
    #expect(coordinator.deliveredBlockCount == 2)
    #expect(coordinator.consumeReasons() == [.command, .synthetic])
  }

  @Test(
    "Concurrent producer threads never miss a wake across epoch capture and block delivery",
    .enabled(if: !isWASI)
  )
  func concurrentProducersNeverMissWake() {
    let scheduler = FakeWakeScheduler()
    let coordinator = MainLoopWakeCoordinator { block in
      scheduler.enqueue(block)
    }

    let producerCount = 4
    let signalsPerProducer = 500
    let produced = Atomic<Int>(0)
    let workersDone = Atomic<Int>(0)

    var workers: [NativeWorker] = []
    for index in 0..<producerCount {
      let reason: MainLoopWakeReason = index.isMultiple(of: 2) ? .command : .synthetic
      let worker = NativeWorker(name: "wake-prod-\(index)") {
        for _ in 0..<signalsPerProducer {
          produced.add(1, ordering: .acquiringAndReleasing)
          coordinator.signal(reason)
        }
        workersDone.add(1, ordering: .acquiringAndReleasing)
      }
      if let worker {
        workers.append(worker)
      }
    }
    #expect(workers.count == producerCount)

    var observedCount = 0
    var observedMask: MainLoopWakeReason = []
    while true {
      let captured = coordinator.captureEpochAndConsumeReasons()
      observedMask.formUnion(captured.reasons)
      observedCount = produced.load(ordering: .acquiring)
      _ = scheduler.drainAll()

      if workersDone.load(ordering: .acquiring) == producerCount
        && observedCount == producerCount * signalsPerProducer
        && !coordinator.shouldSkipSleep(since: captured.epoch)
        && scheduler.pendingCount == 0
      {
        break
      }
    }

    for worker in workers {
      worker.join()
    }

    #expect(observedCount == producerCount * signalsPerProducer)
    #expect(observedMask == [.command, .synthetic])
    #expect(coordinator.currentEpoch == UInt64(producerCount * signalsPerProducer))
    #expect(coordinator.scheduledBlockCount == coordinator.deliveredBlockCount)
    #expect(
      coordinator.scheduledBlockCount + coordinator.coalescedSignalCount
        == UInt64(producerCount * signalsPerProducer)
    )
  }
}
