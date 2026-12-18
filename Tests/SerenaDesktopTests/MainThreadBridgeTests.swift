import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

@Suite("MainThreadBridge slicing, sink precedence, and cancellation")
struct MainThreadBridgeTests {
  private static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 5,
      useMockLaunchContext: true)
  }

  @Test("Bounded FIFO command slicing preserves leftovers ahead of new arrivals and in finish")
  func boundedCommandSlicingAndFinish() {
    let commands = DesktopThreadCommands<Void>()
    let order = Mutex<[Int]>([])
    let loop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil)

    for index in 0..<10 {
      commands.enqueue { _ in order.withLock { $0.append(index) } }
    }
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    let firstSlice = commands.drainSlice(maxCount: 4)
    #expect(firstSlice.count == 4)
    for command in firstSlice { command(loop) }
    #expect(order.withLock { $0 } == [0, 1, 2, 3])
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    // New arrivals must stay behind remaining FIFO leftovers [4, 5, 6, 7, 8, 9].
    commands.enqueue { _ in order.withLock { $0.append(10) } }
    commands.enqueue { _ in order.withLock { $0.append(11) } }

    // Closing admission rejects new SDK submissions while keeping buffered leftovers in finish().
    #expect(!commands.finish())
    #expect(!commands.submit { done in done() })

    let secondSlice = commands.drainSlice(maxCount: 4)
    for command in secondSlice { command(loop) }
    #expect(order.withLock { $0 } == [0, 1, 2, 3, 4, 5, 6, 7])
    #expect(!commands.finish())

    let finalSlice = commands.drainSlice(maxCount: 64)
    for command in finalSlice { command(loop) }
    #expect(order.withLock { $0 } == Array(0..<12))
    #expect(!commands.hasQueuedCommands)
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }

  @Test("hasPending and finish track active suspended SDK calls and emit final closed wake")
  func activeSDKCallsAndClosedWake() async {
    let commands = DesktopThreadCommands<Void>()
    let wakeCount = Mutex(0)
    commands.wake.setPrimary(DesktopChannelWakeHandle { wakeCount.withLock { $0 += 1 } })
    let loop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false)

    let release = Mutex<(@Sendable () -> Void)?>(nil)
    let accepted = commands.submit { done in
      release.withLock { $0 = done }
    }
    #expect(accepted)
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    for command in commands.drainSlice(maxCount: 4) { command(loop) }
    let started = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      release.withLock { $0 != nil }
    }
    #expect(started)
    #expect(!commands.hasQueuedCommands)
    #expect(commands.hasPending)
    #expect(!commands.finish())

    let wakesBeforeDone = wakeCount.withLock { $0 }
    let done = release.withLock { current -> (@Sendable () -> Void)? in
      defer { current = nil }
      return current
    }
    done?()

    #expect(wakeCount.withLock { $0 } == wakesBeforeDone + 1)
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }

  #if !os(WASI)
    @Test("A closed task-local sink never falls through to an active native session")
    func closedTaskLocalDoesNotFallThroughToNative() async throws {
      try await #require(processExitsWith: .success) {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
          _ = alarm(10)
        #endif
        try await Self.exerciseClosedTaskLocalPrecedence()
      }
    }

    private static func exerciseClosedTaskLocalPrecedence() async throws {
      let closedLocal = DesktopThreadCommands<Void>()
      let delegate = MainThreadBridge.$local.withValue(closedLocal) {
        MainThreadBridge.currentSession
      }
      precondition(delegate != nil)
      precondition(closedLocal.finish())
      let liveNative = DesktopThreadCommands<Void>()
      defer { _ = liveNative.finish() }

      let nativeReady = OSConditionLock()
      let nativePublished = Mutex(false)
      let releaseNative = Mutex(false)
      let observedFallback = Mutex(false)

      let sessionTask = Task {
        try await runOffCooperativePool(name: "test.bridge.nativehold") {
          try MainThreadBridge.withSession(liveNative, nativeSession: true) {
            nativeReady.withLock {
              nativePublished.withLock { $0 = true }
              nativeReady.signal()
              nativeReady.wait { !releaseNative.withLock { $0 } }
            }
          }
        }
      }

      let published = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
        nativePublished.withLock { $0 }
      }
      precondition(published)

      defer {
        nativeReady.withLock {
          releaseNative.withLock { $0 = true }
          nativeReady.signal()
        }
      }

      precondition(delegate?.run { observedFallback.withLock { $0 = true } } == false)
      do {
        _ = try await delegate?.runAsync { 23 }
        preconditionFailure("Closed delegate targeted another session")
      } catch MainThreadBridge.Error.inactive {}

      let syncAccepted = MainThreadBridge.$local.withValue(closedLocal) {
        MainThreadBridge.run { observedFallback.withLock { $0 = true } }
      }
      precondition(!syncAccepted)

      let asyncRejected: Bool = await MainThreadBridge.$local.withValue(closedLocal) {
        do {
          _ = try await MainThreadBridge.runAsync {
            observedFallback.withLock { $0 = true }
            return 1
          }
          return false
        } catch MainThreadBridge.Error.inactive {
          return true
        } catch {
          return false
        }
      }
      precondition(asyncRejected)

      precondition(MainThreadBridge.currentSession == nil)
      precondition(!MainThreadBridge.run {})
      precondition(!liveNative.hasQueuedCommands)
      precondition(!observedFallback.withLock { $0 })

      nativeReady.withLock {
        releaseNative.withLock { $0 = true }
        nativeReady.signal()
      }
      try await sessionTask.value
    }
  #endif

  @Test("A bound foreign callback inherits the originating session through suspension")
  func boundSessionSurvivesSuspension() async throws {
    let completed = Mutex(false)
    let controller = DesktopAppController()
    _ = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() }, options: Self.options, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          defer { controller.requestStop() }
          let session = try #require(MainThreadBridge.currentSession)
          let result = try await Task.detached {
            #expect(MainThreadBridge.currentSession == nil)
            #expect(!MainThreadBridge.run { Issue.record("Unbound task was accepted") })
            return try await session.runAsync {
              try await Task.sleep(for: .milliseconds(2))
              return MainThreadBridge.run { completed.withLock { $0 = true } }
            }
          }.value
          #expect(result)
        })
    }
    #expect(completed.withLock { $0 })
  }

  @Test("Cooperative cancellation works before enqueue, while queued, and after suspension")
  func cooperativeCancellationStages() async throws {
    // 1. Cancelled before enqueue: zero commands queued and zero active calls.
    let preCancelSink = DesktopThreadCommands<Void>()
    let preCancelled = Task<Void, any Error> {
      try await MainThreadBridge.$local.withValue(preCancelSink) {
        await Task.yield()
        try await MainThreadBridge.runAsync {
          Issue.record("Pre-cancelled SDK operation should not run")
          return
        }
      }
    }
    preCancelled.cancel()
    await #expect(throws: CancellationError.self) {
      try await preCancelled.value
    }
    #expect(!preCancelSink.hasPending)
    #expect(preCancelSink.finish())

    // 2. Cancelled while queued before Thread 0 drains the command.
    let queuedSink = DesktopThreadCommands<Void>()
    let queuedLoop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false)
    let queuedTask = Task<Void, any Error> {
      try await MainThreadBridge.$local.withValue(queuedSink) {
        try await MainThreadBridge.runAsync {
          Issue.record("Queued cancelled SDK operation should not execute")
          return
        }
      }
    }
    let wasQueued = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      queuedSink.hasQueuedCommands
    }
    #expect(wasQueued)
    queuedTask.cancel()
    for command in queuedSink.drainSlice(maxCount: 8) { command(queuedLoop) }
    await #expect(throws: CancellationError.self) {
      try await queuedTask.value
    }
    let drained = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      !queuedSink.hasPending
    }
    #expect(drained)
    #expect(queuedSink.finish())

    // 3. Cancelled after suspension inside a live session.
    let controller = DesktopAppController()
    let entered = Mutex(false)
    _ = try await runOffCooperativePool(name: "test.bridge.cancel.suspended") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() }, options: Self.options, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          defer { controller.requestStop() }
          let task = Task {
            try await MainThreadBridge.runAsync {
              MainActor.preconditionIsolated()
              entered.withLock { $0 = true }
              try await Task.sleep(for: .seconds(5))
            }
          }
          let started = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            entered.withLock { $0 }
          }
          #expect(started)
          task.cancel()
          await #expect(throws: CancellationError.self) {
            try await task.value
          }
        })
    }
  }

  #if !os(WASI)
    @Test(
      "Concurrent native withSession throws invalidConfiguration without clearing active sink"
    )
    func concurrentNativeSessionPreservesActiveSink() async throws {
      try await #require(processExitsWith: .success) {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
          _ = alarm(10)
        #endif
        let first = DesktopThreadCommands<Void>()
        let second = DesktopThreadCommands<Void>()
        defer {
          _ = first.finish()
          _ = second.finish()
        }

        try MainThreadBridge.withSession(first, nativeSession: true) {
          var rejected = false
          do {
            try MainThreadBridge.withSession(second, nativeSession: true) {
              preconditionFailure("Concurrent native session should not execute")
            }
          } catch DesktopAppError.invalidConfiguration("A desktop session is already running") {
            rejected = true
          }
          precondition(rejected)
          precondition(MainThreadBridge.currentSession == nil)
          precondition(!MainThreadBridge.run {})
          let firstSession = MainThreadBridge.$local.withValue(first) {
            MainThreadBridge.currentSession
          }
          let accepted = firstSession?.run {}
          precondition(accepted == true)
          precondition(first.hasQueuedCommands)
          precondition(!second.hasPending)
          _ = first.drain()
        }
      }
    }
  #endif

  @Test("Shutdown aborts queued SDK calls once and discards internal commands")
  func abortQueuedSDKCallsOnShutdown() async {
    let commands = DesktopThreadCommands<Void>()
    let queuedAsync = Task {
      try await MainThreadBridge.$local.withValue(commands) {
        try await MainThreadBridge.runAsync {
          Issue.record("Aborted runAsync should not execute")
          return 1
        }
      }
    }
    let queued = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      commands.hasPending && commands.hasQueuedCommands
    }
    #expect(queued)

    commands.enqueue { _ in Issue.record("Internal command ran during shutdown") }
    commands.abortPendingForShutdown()
    commands.abortPendingForShutdown()

    await #expect(throws: MainThreadBridge.Error.inactive) {
      _ = try await queuedAsync.value
    }
    #expect(!commands.submit { done in done() })
    #expect(!commands.hasQueuedCommands)
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }
}
