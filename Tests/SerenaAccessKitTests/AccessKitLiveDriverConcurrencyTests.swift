#if os(macOS) || os(Linux)
  import SerenaA11y
  import SerenaAccessKit
  import SerenaCore
  import SerenaLayout
  import Synchronization
  import Testing

  @Suite("AccessKitLiveDriver Concurrency & Re-entrancy")
  struct AccessKitLiveDriverConcurrencyTests {
    @Test("Re-entrant action callback during deliverUpdate calling close() never deadlocks")
    func reentrantCallbackDuringDeliverUpdateDoesNotDeadlock() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "updatereenter",
        config: MockDylibConfig(emitSampleActionsOnUpdate: true)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      var encoder = AccessKitAdapter()
      let submitted = encoder.submit(AccessKitLiveDriverMockTests.makeNativeTestTree())
      let encoded = try #require(submitted)

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      let sawAttachedBeforeClose = Mutex(false)
      let sawReentrantDeliverFalse = Mutex(false)
      let sawDetachedAfterClose = Mutex(false)
      let callbackCount = Atomic<Int>(0)

      driver.setActionCallback { _ in
        callbackCount.wrappingAdd(1, ordering: .relaxed)
        sawAttachedBeforeClose.withLock { $0 = driver.isAttachedToNativeAdapter }
        sawReentrantDeliverFalse.withLock { $0 = !driver.deliverUpdate(encoded) }
        driver.close()
        sawDetachedAfterClose.withLock { $0 = !driver.isAttachedToNativeAdapter }
      }

      #expect(driver.attachNativeAdapter(windowHandle: 0x1300) == true)
      #expect(driver.deliverUpdate(encoded) == true)

      #expect(callbackCount.load(ordering: .acquiring) == 1)
      #expect(sawAttachedBeforeClose.withLock { $0 } == true)
      #expect(sawReentrantDeliverFalse.withLock { $0 } == true)
      #expect(sawDetachedAfterClose.withLock { $0 } == true)
      #expect(driver.isClosed == true)
      #expect(driver.isAttachedToNativeAdapter == false)
      #expect(driver.deliverUpdate(encoded) == false)

      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(log.contains("ACTION_LEAK_CHECK allocated=6 freed=6"))
      #expect(log.contains("ADAPTER_FREE_DONE"))
      #expect(!log.contains("CONCURRENT_RACE"))
      #expect(!log.contains("DOUBLE_SUBCLASS"))
    }

    @Test("Action callback during adapter teardown is freed but not dispatched")
    func reentrantCallbackDuringTeardownDoesNotDeadlock() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "teardownreenter",
        config: MockDylibConfig(fireActionOnFree: true, emitSampleActionsOnUpdate: false)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      driver.setActionCallback { _ in Issue.record("Action reached a detached window") }
      #expect(driver.attachNativeAdapter(windowHandle: 0x1400))
      driver.detachNativeAdapter()
      #expect(driver.isAttachedToNativeAdapter == false)

      #expect(driver.attachNativeAdapter(windowHandle: 0x1500) == true)
      driver.close()
      #expect(driver.isClosed == true)

      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(log.contains("ACTION_LEAK_CHECK allocated=1 freed=1"))
      #expect(log.contains("ACTION_LEAK_CHECK allocated=2 freed=2"))
      #expect(!log.contains("CONCURRENT_RACE"))
    }

    @Test("close() racing in-flight detachNativeAdapter() waits for platformAdapterFree to finish")
    func closeWaitsForInFlightDetachAdapterFree() async throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "closewaits",
        config: MockDylibConfig(sleepOnFreeMs: 60, emitSampleActionsOnUpdate: false)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.attachNativeAdapter(windowHandle: 0x1700) == true)

      let detachTask = Task.detached {
        driver.detachNativeAdapter()
      }

      var sawFreeStart = false
      for _ in 0..<200 {
        let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
        if log.contains("ADAPTER_FREE_START") {
          sawFreeStart = true
          break
        }
        try await Task.sleep(for: .milliseconds(2))
      }
      #expect(sawFreeStart == true)

      driver.close()
      let logRightAfterClose = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(logRightAfterClose.contains("ADAPTER_FREE_DONE"))
      #expect(!logRightAfterClose.contains("CONCURRENT_RACE"))

      await detachTask.value
      #expect(driver.isClosed == true)
    }

    @Test("Concurrent attachNativeAdapter() calls serialize without double-subclassing")
    func concurrentAttachNativeAdapterSerializedNoDoubleSubclass() async throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "attachrace",
        config: MockDylibConfig(sleepOnFreeMs: 5, emitSampleActionsOnUpdate: false)
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      await withTaskGroup(of: Void.self) { group in
        for worker in 0..<6 {
          group.addTask {
            for step in 0..<4 {
              let handle = UInt(0x2100 + worker * 16 + step)
              _ = driver.attachNativeAdapter(windowHandle: handle)
            }
          }
        }
      }

      #expect(driver.isAttachedToNativeAdapter == true)
      driver.close()

      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      let lines = log.split(separator: "\n").map(String.init)
      let newCount = lines.count(where: { $0 == "ADAPTER_NEW" })
      let freeCount = lines.count(where: { $0 == "ADAPTER_FREE" })
      #expect(newCount == 24)
      #expect(freeCount == 24)
      #expect(!log.contains("CONCURRENT_RACE"))
      #expect(!log.contains("DOUBLE_SUBCLASS"))
    }

    @Test("Concurrent deliverUpdate racing close() stays serialized with zero UAF")
    func concurrentDeliverUpdateAndCloseSerialization() async throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "race",
        config: MockDylibConfig()
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.attachNativeAdapter(windowHandle: 0x2000) == true)
      var encoder = AccessKitAdapter()
      let submitted = encoder.submit(AccessKitLiveDriverMockTests.makeNativeTestTree())
      let encoded = try #require(submitted)

      await withTaskGroup(of: Void.self) { group in
        for worker in 0..<8 {
          group.addTask {
            for step in 0..<12 {
              _ = driver.deliverUpdate(encoded)
              if worker == 3 && step == 4 {
                driver.close()
              }
            }
          }
        }
        group.addTask {
          driver.close()
        }
      }

      #expect(driver.isClosed == true)
      #expect(driver.deliverUpdate(encoded) == false)
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(!log.contains("CONCURRENT_RACE"))
      let lines = log.split(separator: "\n").map(String.init)
      #expect(lines.count(where: { $0 == "ADAPTER_FREE" }) == 1)
      if let freeIdx = lines.firstIndex(of: "ADAPTER_FREE"),
        let unloadIdx = lines.firstIndex(of: "DYLIB_UNLOAD")
      {
        #expect(freeIdx < unloadIdx)
      }
    }
  }
#endif
