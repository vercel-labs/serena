import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

private struct TwoWindowApp: App {
  var body: some Scene {
    Window("First", id: "first", width: 180, height: 120) { Text("First") }
    Window("Second", id: "second", width: 180, height: 120) { Text("Second") }
  }
}

private struct DynamicMainLoopApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 120) { Text("Primary") }
    Window("Detail", id: "detail", width: 180, height: 120, autoOpen: false) { Text("Detail") }
  }
}

@Suite("DesktopLifecycle MainLoopOwner integration", .serialized)
struct DesktopMainLoopLifecycleTests {
  static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, visible: false, enableAccessibility: false,
      maxDurationSeconds: 5, useMockLaunchContext: true)
  }

  @Test("Deferred host close waits for display-source retirement acknowledgement")
  func deferredHostCloseWaitsForRetirement() async throws {
    let hostBox = Mutex<FakeDisplaySourceHost?>(nil)
    let controller = DesktopAppController()
    let releaseSeenBeforeClose = Mutex(false)
    let closedAfterAck = Mutex(false)

    let stats = try await runOffCooperativePool(name: "test.mainloop.retire") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(
              backend: "x11", source: .posixReadDescriptor(11, displayIdentity: 0x1001))
          ) {
            closedAfterAck.withLock { $0 = !owner.hasPendingRetirements }
          }
          hostBox.withLock { $0 = host }
          return host
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      Task {
        let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          owner.hasPendingRetirements
        }
        #expect(retiring)
        let host = hostBox.withLock { $0 }
        releaseSeenBeforeClose.withLock { $0 = host?.closeCount == 0 }
        #expect(host?.hasExternalWakeSink == false)
        owner.acknowledgeAllRetirements()
      }
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in controller.requestStop() },
            report: { $0 })
        }
      }
    }

    let host = try #require(hostBox.withLock { $0 })
    #expect(stats.windowsOpened == 1)
    #expect(releaseSeenBeforeClose.withLock { $0 })
    #expect(closedAfterAck.withLock { $0 })
    #expect(host.closeCount == 1)
    #expect(host.activeExternalWaitCount == 0)
  }

  @Test("Second initial window display-source registration failure rolls back first window")
  func initialBatchRegistrationFailureRollback() async throws {
    let hosts = Mutex<[FakeDisplaySourceHost]>([])
    let created = Mutex(0)
    let controller = DesktopAppController()

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.rollback") {
        let owner = FakeDesktopMainLoopOwner()
        owner.failRegisterAtIndex.withLock { $0 = 1 }
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller,
          windowFactory: { config in
            let idx = created.withLock { current -> Int in
              let next = current
              current += 1
              return next
            }
            let host = FakeDisplaySourceHost(
              config: config,
              descriptor: DisplaySourceDescriptor(
                backend: "x11",
                source: .posixReadDescriptor(
                  Int32(20 + idx), displayIdentity: UInt(0x2000 + idx)))
            )
            hosts.withLock { $0.append(host) }
            return host
          },
          accessKitDriverFactory: nil,
          nativeSession: false,
          mainLoop: owner
        )
        Task {
          let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            owner.hasPendingRetirements
          }
          if retiring { owner.acknowledgeAllRetirements() }
        }
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            let catalog = await AppSceneCatalog.resolve(TwoWindowApp())
            return DesktopLaunchPlan(
              catalog: catalog, hooks: DesktopLoopHooks(), onWindowsReady: nil, report: { $0 })
          }
        }
      }
      Issue.record("Expected DesktopAppError.invalidConfiguration on registration failure")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected DesktopAppError: \(error)")
        return
      }
      #expect(detail.contains("TestOS/x11"))
    }

    let opened = hosts.withLock { $0 }
    #expect(opened.count == 2)
    #expect(opened.allSatisfy { $0.closeCount == 1 && !$0.hasExternalWakeSink })
  }

  @Test("Dynamic display-source failure stops cleanly while joining accepted suspended SDK work")
  func dynamicRegistrationFailureJoinsSuspendedBridgeCall() async throws {
    let hosts = Mutex<[FakeDisplaySourceHost]>([])
    let created = Mutex(0)
    let controller = DesktopAppController()
    let suspendedJoined = Mutex(false)

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.dynamicfail") {
        let owner = FakeDesktopMainLoopOwner()
        owner.failRegisterAtIndex.withLock { $0 = 1 }
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller,
          windowFactory: { config in
            let idx = created.withLock { current -> Int in
              let next = current
              current += 1
              return next
            }
            let host = FakeDisplaySourceHost(
              config: config,
              descriptor: DisplaySourceDescriptor(
                backend: "x11",
                source: .posixReadDescriptor(
                  Int32(30 + idx), displayIdentity: UInt(0x3000 + idx)))
            )
            hosts.withLock { $0.append(host) }
            return host
          },
          accessKitDriverFactory: nil,
          nativeSession: false,
          mainLoop: owner
        )
        Task {
          let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            owner.hasPendingRetirements
          }
          if retiring { owner.acknowledgeAllRetirements() }
        }
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            let catalog = await AppSceneCatalog.resolve(DynamicMainLoopApp())
            let hooks = DesktopLoopHooks(onAfterEventLoopExit: {
              try? await MainThreadBridge.runAsync {
                try? await Task.sleep(for: .milliseconds(10))
                suspendedJoined.withLock { $0 = true }
              }
            })
            return DesktopLaunchPlan(
              catalog: catalog, hooks: hooks,
              onWindowsReady: { handles in
                await handles[0].appHost.environment.openWindow(id: "detail")
              },
              report: { $0 })
          }
        }
      }
      Issue.record("Expected dynamic display-source registration failure")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected DesktopAppError: \(error)")
        return
      }
      #expect(detail.contains("TestOS/x11"))
    }

    #expect(suspendedJoined.withLock { $0 })
    let opened = hosts.withLock { $0 }
    #expect(opened.count == 2)
    #expect(opened.allSatisfy { $0.closeCount == 1 })
  }

  #if !os(WASI)
    @Test(
      "Irrecoverable executor loss during a suspended SDK call terminates with a diagnostic"
    )
    func executorLossWhileSuspended() async throws {
      let result = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) {
        _ = Task.detached {
          try await Task.sleep(for: .seconds(8))
          fatalError("Missing executor-loss diagnostic")
        }
        _ = try await runOffCooperativePool(name: "test.mainloop.loss") {
          let owner = FakeDesktopMainLoopOwner()
          let loop = DesktopLifecycle<DesktopWindowStats>(
            options: Self.options, controller: DesktopAppController(), windowFactory: nil,
            accessKitDriverFactory: nil, nativeSession: false, mainLoop: owner)
          return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
            try loop.run {
              try await MainThreadBridge.runAsync {
                Task { @MainActor in
                  owner.forceModeUnavailableOnService.withLock { $0 = true }
                  owner.wakeSink.signal(.general)
                }
                try await Task.sleep(for: .seconds(12))
              }
              preconditionFailure("Executor resumed a suspended SDK call after loss")
            }
          }
        }
      }
      let diagnostic = String(decoding: result.standardErrorContent, as: UTF8.self)
      #expect(diagnostic.contains(DesktopMainLoopPlatform.modeUnavailableMessage))
    }
  #endif

  @Test("Native launches in tasks or on workers fail before a custom factory can run")
  func rejectsInvalidNativeEntry() async throws {
    let factoryEntered = Mutex(false)
    let launch: @Sendable () throws -> Void = {
      _ = try DesktopAppLauncher.run(
        makeApp: { () async throws -> SingleWindowLoopApp in
          factoryEntered.withLock { $0 = true }
          throw TestWindowError.callbackFailed
        },
        windowFactory: { MockDesktopWindowHost(config: $0) })
    }
    _ = await MainActor.run {
      #expect(throws: DesktopAppError.self) { try launch() }
    }
    await #expect(throws: DesktopAppError.self) {
      try await runOffCooperativePool(name: "test.invalid.native.worker", launch)
    }
    #expect(!factoryEntered.withLock { $0 })
    #expect(MainThreadBridge.currentSession == nil)
  }

  @Test("Pre-sleep wake arriving during rearm skips waitOnce via epoch check")
  func preSleepWakeSkipsSleep() async throws {
    let controller = DesktopAppController()
    let waitsObserved = Mutex(0)
    let rearmsObserved = Mutex(0)

    _ = try await runOffCooperativePool(name: "test.mainloop.presleep") {
      let owner = FakeDesktopMainLoopOwner()
      owner.injectWakeOnRearm.withLock { $0 = true }
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(backend: "dummy", source: .none)
          )
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      defer {
        waitsObserved.withLock { $0 = owner.waitCount.withLock { $0 } }
        rearmsObserved.withLock { $0 = owner.rearmCount.withLock { $0 } }
      }
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in
              let sawRearm = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
                owner.rearmCount.withLock { $0 >= 1 }
              }
              #expect(sawRearm)
              controller.requestStop()
            },
            report: { $0 })
        }
      }
    }

    #expect(rearmsObserved.withLock { $0 } >= 1)
    #expect(rearmsObserved.withLock { $0 } > waitsObserved.withLock { $0 })
  }
}

extension DesktopMainLoopLifecycleTests {
  @Test("Stopping before slot creation keeps the remaining initial host pumping during teardown")
  func preStoppedSessionPumpsInitialHosts() async throws {
    let hosts = Mutex<[FakeDisplaySourceHost]>([])
    let controller = DesktopAppController()
    controller.requestStop()
    _ = try await runOffCooperativePool(name: "test.mainloop.initialstop") {
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config, descriptor: .init(backend: "windows", source: .none))
          hosts.withLock { $0.append(host) }
          return host
        },
        accessKitDriverFactory: nil, nativeSession: false, mainLoop: FakeDesktopMainLoopOwner())
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(TwoWindowApp())
          let hooks = DesktopLoopHooks(
            onWindowBootstrap: { _ in Issue.record("Unexpected window bootstrap") },
            onAfterEventLoopExit: {
              let opened = hosts.withLock { $0 }
              guard opened.count == 2 else {
                Issue.record("Expected two registered initial hosts")
                return
              }
              opened[0].close()
              let peer = opened[1]
              peer.enqueueSynthetic(.focusChange(true))
              let pumped = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
                !peer.hasNonEmptyDesktopDisplayBacklog
              }
              #expect(pumped && peer.windowState.isOpen)
            })
          return DesktopLaunchPlan(
            catalog: catalog, hooks: hooks, onWindowsReady: nil, report: { $0 })
        }
      }
    }
    let opened = hosts.withLock { $0 }
    #expect(opened.count == 2)
    #expect(opened.last?.drainBatchCalls ?? 0 > 0)
    #expect(opened.allSatisfy { $0.teardownCount == 1 })
  }

  @Test("A closed first slot cannot mask a live pump or steal the selected peer's event batch")
  @AppActor
  func pumpSkipsClosedSlots() async {
    let loop = DesktopLifecycle<DesktopWindowStats>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false, mainLoop: FakeDesktopMainLoopOwner())
    loop.machine = .init(initialState: .available(.active))
    for id in ["first", "second"] {
      let descriptor = WindowSceneDescriptor(
        id: id, title: id, width: 160, height: 96, isGroup: false,
        makeRoot: { AnyView(Text(id)) }, applyEnvironment: { _ in })
      let app = await SerenaAppHost.start(
        root: descriptor.makeRoot(), width: 160, height: 96, preferNativeWebGPU: false)
      let host = FakeDisplaySourceHost(
        config: WindowConfig(title: id, width: 160, height: 96),
        descriptor: .init(backend: "windows", source: .none))
      let context = DesktopWindowContext(
        windowID: id, hostGeneration: loop.allocateHostGeneration(), descriptor: descriptor,
        host: host, appState: DesktopWindowAppState(appHost: app, inheritedRefreshHz: nil),
        shellControls: DesktopShellControlStore(
          initialWindowState: host.windowState, wakeHandle: host.wakeHandle),
        appChannel: DesktopAppWorkChannel(), renderChannel: DesktopRenderSignalChannel(),
        a11yBridge: nil, controller: loop.controller,
        statsStore: DesktopSessionStatsStore(windowsOpened: 2, videoDriver: "windows"),
        options: Self.options, elapsedSeconds: { 0 })
      loop.activeSlots.append(DesktopWindowSlot(context: context))
    }
    let slots = loop.activeSlots
    let first = slots[0].context
    let second = slots[1].context
    let previous = loop.pumpTarget?.identity
    first.host.close()
    second.host.enqueueSynthetic(.focusChange(true))
    #expect(loop.pumpTarget?.windowID == second.windowID)
    _ = loop.drainNativeEventBatch(expectedPrimary: previous)
    #expect(second.appChannel.drainPending() == nil)
    _ = loop.drainNativeEventBatch(expectedPrimary: loop.pumpTarget?.identity)
    #expect(second.appChannel.drainPending()?.events == [.focusChange(true)])
    #expect(first.appChannel.drainPending() == nil)

    loop.activeSlots = []
    loop.closing = slots
    #expect(loop.pumpTarget?.windowID == second.windowID)
    loop.closing = [slots[0]]
    loop.draining = slots
    #expect(loop.pumpTarget?.windowID == second.windowID)
    second.host.close()
    #expect(loop.pumpTarget == nil)
    for slot in slots { await slot.context.appState.clearWakeAndDetachSurface() }
  }
}
