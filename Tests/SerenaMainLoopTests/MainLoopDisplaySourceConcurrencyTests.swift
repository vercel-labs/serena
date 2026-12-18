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

@Suite("MainLoopDisplaySourceRegistry Lifecycle & Concurrency")
struct MainLoopDisplaySourceConcurrencyTests {
  @Test("Deallocating a registry with an active suspended source cancels and balances suspendCount")
  func deinitRetiresAndBalancesSuspendedSource() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory()
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(55, displayIdentity: 0x9001)
    )

    var capturedSource: MockDisplayReadSource?
    do {
      let registry = MainLoopDisplaySourceRegistry(
        wakeCoordinator: coordinator,
        sourceFactory: factory
      )
      try registry.register(descriptor)
      let source = factory.createdSources[0]
      capturedSource = source

      source.fireEvent()
      #expect(source.suspendCount == 1)
      _ = coordinator.consumeReasons()
      // `registry` drops here without explicit `release` or `retireAll`.
    }

    guard let source = capturedSource else {
      Issue.record("Expected mock source to be created")
      return
    }
    #expect(source.isCancelled)
    #expect(source.suspendCount == 0)
    #expect(source.operationLog == ["resume", "suspend", "cancel", "resume"])
    #expect(source.deliverPendingCancel())
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Synchronous cancel handlers inside cancel and resume never deadlock")
  func synchronousCancelHandlerDoesNotDeadlock() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory(synchronousCancel: true)
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )

    // Case 1: Active source fires cancelHandler synchronously inside `cancel()`.
    let activeDesc = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(60, displayIdentity: 0x9101)
    )
    try registry.register(activeDesc)
    registry.release(activeDesc)
    #expect(!registry.hasPendingRetirements)
    #expect(registry.pendingRetirementCount == 0)
    #expect(coordinator.consumeReasons() == [.retirement])

    // Case 2: Suspended source fires cancelHandler synchronously inside balancing `resume()`.
    let suspendedDesc = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(61, displayIdentity: 0x9102)
    )
    try registry.register(suspendedDesc)
    let suspendedSource = factory.createdSources[1]
    suspendedSource.fireEvent()
    _ = coordinator.consumeReasons()

    registry.release(suspendedDesc)
    #expect(suspendedSource.suspendCount == 0)
    #expect(!registry.hasPendingRetirements)
    #expect(registry.pendingRetirementCount == 0)
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Duplicate cancel-handler delivery never underflows pendingRetirementCount")
  func duplicateCancelHandlerDoesNotUnderflow() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory()
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(62, displayIdentity: 0x9201)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]
    registry.release(descriptor)
    #expect(registry.pendingRetirementCount == 1)

    #expect(source.deliverPendingCancel())
    #expect(registry.pendingRetirementCount == 0)
    #expect(coordinator.consumeReasons() == [.retirement])

    // Spurious duplicate cancel callback must be ignored completely.
    source.forceFireCancelHandler()
    #expect(registry.pendingRetirementCount == 0)
    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.peekReasons().isEmpty)
  }

  @Test(
    "Concurrent event, rearm, and retirement never suspend after cancel or unbalance count",
    .enabled(if: !isWASI)
  )
  func concurrentEventRearmAndRetireStaySerialized() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory()
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )

    for iteration in 0..<200 {
      let descriptor = DisplaySourceDescriptor(
        backend: "x11",
        source: .posixReadDescriptor(
          Int32(100 + iteration),
          displayIdentity: UInt(0xA000 + iteration)
        )
      )
      try registry.register(descriptor)
      let source = factory.createdSources[iteration]

      let startFlag = Atomic<Bool>(false)
      let worker = NativeWorker(name: "src-event-\(iteration)") {
        while !startFlag.load(ordering: .acquiring) {}
        for _ in 0..<8 {
          source.fireEvent()
        }
      }

      startFlag.store(true, ordering: .releasing)
      registry.rearmBeforeSleep()
      registry.release(descriptor)
      worker?.join()

      #expect(!source.suspendAfterCancelObserved)
      #expect(source.isCancelled)
      #expect(source.suspendCount == 0)
      #expect(source.deliverPendingCancel())
    }

    #expect(!registry.hasPendingRetirements)
    #expect(registry.activeSourceCount == 0)
  }

  @Test("Async retirement acknowledgement wakes the owner and flips shouldSkipSleep")
  func asyncRetirementWakesOwner() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory(deliversOnMainLoop: false)
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(50, displayIdentity: 0x8001)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]
    let capturedBefore = coordinator.captureEpochAndConsumeReasons()
    #expect(!coordinator.shouldSkipSleep(since: capturedBefore.epoch))

    registry.release(descriptor)
    #expect(registry.hasPendingRetirements)
    #expect(coordinator.scheduledBlockCount == 0)

    #expect(source.deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.scheduledBlockCount == 1)
    #expect(coordinator.shouldSkipSleep(since: capturedBefore.epoch))
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Main-loop-inline read source records display and retirement without extra wake blocks")
  func inlineMainLoopSourceAvoidsSpuriousWakeBlocks() throws {
    let coordinator = MainLoopWakeCoordinator { block in block() }
    let factory = MockDisplayReadSourceFactory(deliversOnMainLoop: true)
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(70, displayIdentity: 0x9301)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]
    let beforeEvent = coordinator.captureEpochAndConsumeReasons()

    source.fireEvent()
    #expect(source.suspendCount == 1)
    #expect(coordinator.scheduledBlockCount == 0)
    #expect(coordinator.shouldSkipSleep(since: beforeEvent.epoch))
    #expect(coordinator.consumeReasons() == [.display])

    let beforeRetire = coordinator.captureEpochAndConsumeReasons()
    registry.release(descriptor)
    #expect(source.deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.scheduledBlockCount == 0)
    #expect(coordinator.shouldSkipSleep(since: beforeRetire.epoch))
    #expect(coordinator.consumeReasons() == [.retirement])
  }
}
