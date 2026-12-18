import SerenaCore
import SerenaDesktopServices
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

private struct LifecycleApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 130) { Text("Primary") }
    Window("Detail", id: "detail", width: 180, height: 130, autoOpen: false) { Text("Detail") }
  }
}

@Suite("Desktop lifecycle transactions")
struct SessionLifecycleTests {
  @Test("Only the current transaction can publish a slot or release the native host")
  func staleReplies() throws {
    var machine = StateMachineRunner<SessionLifecycleMachine>(initialState: .idle)
    let first = Attempt(rawValue: 1)
    #expect(machine.send(.launch) == .one(.resolve(first)))
    #expect(machine.send(.open).isEmpty)
    #expect(machine.send(.resolved(first)) == .one(.prepare))
    machine.send(.open)
    let opening = machine.attempts.current
    #expect(machine.send(.opened(first)).isEmpty)
    machine.send(.opened(opening))
    let bootstrap = machine.attempts.current
    #expect(machine.send(.bootstrapped(opening)).isEmpty)
    #expect(machine.send(.bootstrapped(bootstrap)) == .one(.activate(.startup)))
    machine.send(.startServices)
    let services = machine.attempts.current
    #expect(machine.send(.started(services)) == .one(.ready))
    machine.send(.open)
    let dynamic = machine.attempts.current
    #expect(machine.state.isLive)
    #expect(machine.send(.opened(opening)).isEmpty)
    machine.send(.opened(dynamic))
    #expect(machine.state.isLive)
    #expect(machine.send(.bootstrapped(bootstrap)).isEmpty)
    let activated = machine.attempts.current
    #expect(machine.send(.bootstrapped(activated)) == .one(.activate(.active)))
    machine.send(.drain)
    #expect(machine.state.isLive)
    let drain = machine.attempts.current
    #expect(machine.send(.drained(bootstrap)).isEmpty)
    #expect(machine.send(.drained(drain)) == .one(.finalize))
    #expect(machine.send(.drained(drain)).isEmpty)
    machine.send(.stop)
    let teardown = machine.attempts.current
    #expect(machine.send(.stopped(drain)).isEmpty)
    #expect(machine.send(.stopped(teardown)) == .one(.finish))
    #expect(machine.send(.launch).isEmpty)
  }

  @Test("Inactive commands fail promptly while an accepted SDK error reaches its caller")
  func bridgeScope() async throws {
    #expect(!MainThreadBridge.run { Issue.record("Inactive command executed") })
    await #expect(throws: MainThreadBridge.Error.inactive) {
      try await MainThreadBridge.runAsync { 42 }
    }
    let sdkCalls = Mutex<[String]>([])
    let controller = DesktopAppController()
    let hooks = DesktopLoopHooks(
      onBeforeEventLoopStart: { _, _ in
        do {
          try await MainThreadBridge.runAsync {
            MainActor.preconditionIsolated()
            try await Task.sleep(for: .milliseconds(1))
            throw TestWindowError.callbackFailed
          }
          Issue.record("The SDK error did not propagate")
        } catch let error as TestWindowError {
          #expect(error == .callbackFailed)
        }
      },
      onAfterEventLoopExit: {
        let accepted = MainThreadBridge.run {
          MainActor.preconditionIsolated()
          sdkCalls.withLock { $0.append("exit") }
        }
        #expect(accepted)
      })
    _ = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: {
          let result = try await MainThreadBridge.runAsync {
            sdkCalls.withLock { $0.append("launch") }
            return 17
          }
          #expect(result == 17)
          return LifecycleApp()
        },
        options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in controller.requestStop() })
    }
    #expect(sdkCalls.withLock { $0 } == ["launch", "exit"])
    #expect(!MainThreadBridge.run { Issue.record("Late command executed") })
  }

  @Test("An active sibling presents while the next slot is suspended and its input quarantined")
  func suspendedBootstrap() async throws {
    let shared = SharedMockQueueWake()
    let hosts = Mutex<[MockDesktopWindowHost]>([])
    let controller = DesktopAppController()
    let didPresent = Mutex(false)
    let hooks = DesktopLoopHooks(onWindowBootstrap: { handle in
      guard handle.windowID == "detail" else { return }
      let (primary, detail) = hosts.withLock { ($0[0], $0[1]) }
      let count = primary.presentCount
      detail.enqueueSynthetic(.resize(width: 215, height: 124))
      detail.enqueueSynthetic(.closeRequested)
      primary.enqueueSynthetic(.resize(width: 311, height: 166))
      let presented = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
        primary.presentCount > count && primary.windowState.width == 311
      }
      #expect(presented)
      #expect(detail.presentCount == 0 && detail.closeCount == 0)
      #expect(detail.windowState.width != 215)
      didPresent.withLock { $0 = presented }
    })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { LifecycleApp() }, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { config in
          let host = MockDesktopWindowHost(config: config, sharedWake: shared)
          hosts.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          await handles[0].appHost.environment.openWindow(id: "detail")
          let closed = await waitUntilDesktopCondition(timeoutMilliseconds: 3_000) {
            hosts.withLock { $0.count == 2 && $0[1].closeCount == 1 }
          }
          #expect(closed)
          #expect(handles[0].host.windowState.isOpen)
          controller.requestStop()
        })
    }
    #expect(didPresent.withLock { $0 })
    #expect(stats.windowsOpened == 2)
    #expect(hosts.withLock { $0.allSatisfy { $0.closeCount == 1 } })
  }

  @Test("Shutdown cancels an in-flight open and joins the hook before closing its host")
  func stopDuringOpen() async throws {
    let controller = DesktopAppController()
    let order = Mutex<[String]>([])
    let hooks = DesktopLoopHooks(
      onWindowBootstrap: { handle in
        guard handle.windowID == "detail" else { return }
        defer { order.withLock { $0.append("bootstrap finished") } }
        try await MainThreadBridge.runAsync {
          controller.requestStop()
          try await Task.sleep(for: .seconds(3))
          Issue.record("Bootstrap was not cancelled")
        }
      },
      onAfterEventLoopExit: { order.withLock { $0.append("shutdown") } })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { LifecycleApp() }, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { config in
          MockDesktopWindowHost(config: config) {
            order.withLock { $0.append(config.title) }
          }
        },
        onWindowsReady: { handles in
          await handles[0].appHost.environment.openWindow(id: "detail")
        })
    }
    #expect(stats.windowsOpened == 2)
    #expect(order.withLock { $0 } == ["bootstrap finished", "shutdown", "Detail", "Primary"])
  }

  private static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 5,
      useMockLaunchContext: true)
  }
}

private struct LazyPanelsApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 130) { Text("Primary") }
    OverlayPanel("First", id: "first", width: 180, height: 130) { Text("First") }
      .windowAutoOpen(false)
    OverlayPanel("Second", id: "second", width: 180, height: 130) { Text("Second") }
      .windowAutoOpen(false)
  }
}

private struct ReopenApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 120) { Text("Primary") }
      .keepAliveWhenAllWindowsClosed()
  }
}

extension SessionLifecycleTests {
  @Test("Same-ID reopen increments primary generation and dynamic open failure rolls back cleanly")
  func sameIDReopenAndDynamicFailureCleanup() async throws {
    let hosts = Mutex<[MockDesktopWindowHost]>([])
    let controller = DesktopAppController()
    let failSecond = Mutex(false)

    // Same-ID reopen produces distinct host instances with independent lifecycle.
    let stats = try await runOffCooperativePool(name: "test.reopen.generation") {
      try DesktopAppLauncher.run(
        makeApp: { ReopenApp() },
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = MockDesktopWindowHost(config: config)
          hosts.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          defer { controller.requestStop() }
          let first = handles[0]
          let openWindow = await first.appHost.environment.openWindow
          first.host.enqueueSynthetic(.closeRequested)
          let closed = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            !first.host.windowState.isOpen
          }
          #expect(closed)
          await openWindow(id: "primary")
          let reopened = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            hosts.withLock { $0.count == 2 && $0[1].presentCount > 0 }
          }
          #expect(reopened)
        })
    }
    let opened = hosts.withLock { $0 }
    #expect(stats.windowsOpened == 2)
    #expect(opened.count == 2)
    #expect(ObjectIdentifier(opened[0]) != ObjectIdentifier(opened[1]))
    #expect(opened.allSatisfy { $0.closeCount == 1 })

    // Dynamic open failure cleans up already-active primary host with zero leaks.
    let primaryBox = Mutex<MockDesktopWindowHost?>(nil)
    await #expect(throws: TestWindowError.secondWindowFailed) {
      try await runOffCooperativePool(name: "test.dynamic.rollback") {
        try DesktopAppLauncher.run(
          makeApp: { LifecycleApp() }, options: Self.options,
          windowFactory: { config in
            if failSecond.withLock({ $0 }) {
              throw TestWindowError.secondWindowFailed
            }
            failSecond.withLock { $0 = true }
            let host = MockDesktopWindowHost(config: config)
            primaryBox.withLock { $0 = host }
            return host
          },
          onWindowsReady: { handles in
            await handles[0].appHost.environment.openWindow(id: "detail")
          })
      }
    }
    #expect(primaryBox.withLock { $0?.closeCount } == 1)
  }

  @Test("Pending and partially drained panel batches survive closing the last window")
  func showAndClose() async throws {
    let controller = DesktopAppController()
    let opened = Mutex<[String]>([])
    let hooks = DesktopLoopHooks(
      onWindowBootstrap: { handle in
        opened.withLock { $0.append(handle.windowID) }
        if handle.windowID != "primary" { controller.requestClose(windowID: handle.windowID) }
      },
      onBeforeEventLoopStart: { handles, controller in
        let panels = await handles[0].appHost.environment.panelController
        panels.show(id: "first")
        panels.show(id: "second")
        controller.requestClose(windowID: "primary")
      })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { LazyPanelsApp() }, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) })
    }
    #expect(stats.windowsOpened == 3)
    #expect(opened.withLock { $0 } == ["primary", "first", "second"])
  }

  enum StartupAction: Sendable, CaseIterable {
    case activate, close, stop
  }

  @Test(
    "Staged clicks need a committed hit-test tree and a live window",
    arguments: StartupAction.allCases)
  func stagedClick(_ action: StartupAction) async throws {
    let controller = DesktopAppController()
    let taps = Mutex(0)
    let hooks = DesktopLoopHooks(onWindowBootstrap: { handle in
      switch action {
      case .activate: break
      case .close: controller.requestClose(windowID: handle.windowID)
      case .stop: controller.requestStop()
      }
    })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.runSingleWindow(
        width: 160, height: 120, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { config in
          let host = MockDesktopWindowHost(config: config)
          host.enqueueSynthetic(.resize(width: 180, height: 140))
          for phase in [PointerPhase.down, .up] {
            host.enqueueSynthetic(
              .pointer(
                .init(
                  position: SIMD2(60, 60), button: .primary, phase: phase)))
          }
          return host
        },
        onWindowsReady: { _ in
          #expect(action == .activate)
          let clicked = await waitUntilDesktopCondition(timeoutMilliseconds: 1_500) {
            taps.withLock { $0 > 0 }
          }
          #expect(clicked)
          controller.requestStop()
        },
        makeRoot: {
          Box().frame(width: 160, height: 120).background(.red)
            .onTapGesture { taps.withLock { $0 += 1 } }
        })
    }
    #expect(taps.withLock { $0 } == (action == .activate ? 1 : 0))
    #expect(stats.eventsDispatched == (action == .activate ? 3 : 0))
    if action != .activate { #expect(stats.framesPresented == 0) }
  }

  #if os(macOS)
    @Test("Apple events arriving during resolution share the shell inbox and use resolved schemes")
    func coldLaunchURLs() async throws {
      let bridge = MacOpenURLBridge()
      let controller = DesktopAppController()
      let urls = Mutex<[String]>([])
      var options = Self.options
      options.appMetadata = AppMetadata(
        identifier: "org.serena.lifecycle", displayName: "Lifecycle", urlSchemes: ["cold"])
      let launch = options
      let stats = try await runOffCooperativePool {
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: launch, controller: controller,
          windowFactory: { MockDesktopWindowHost(config: $0) }, accessKitDriverFactory: nil,
          launchURLBridge: bridge)
        return try loop.run {
          try #require(bridge.isInstalled)
          try #require(bridge.enqueueForTesting("cold://first"))
          try #require(bridge.enqueueForTesting("unregistered://blocked"))
          try #require(bridge.enqueueForTesting("cold://last"))
          let catalog = await AppSceneCatalog.resolve(
            scene: Window("Inbox", width: 200, height: 130) {
              Text("Inbox").onOpenURL { (url: String) in
                urls.withLock { $0.append(url) }
                if url == "cold://last" { controller.requestStop() }
              }
            })
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(), onWindowsReady: nil, report: { $0 })
        }
      }
      #expect(urls.withLock { $0 } == ["cold://first", "cold://last"])
      #expect(stats.eventsDispatched == 2)
      #expect(!bridge.isInstalled)
      await #expect(throws: TestWindowError.callbackFailed) {
        try await runOffCooperativePool {
          let loop = DesktopLifecycle<DesktopWindowStats>(
            options: Self.options, controller: DesktopAppController(), windowFactory: nil,
            accessKitDriverFactory: nil, launchURLBridge: bridge)
          return try loop.run {
            try #require(bridge.isInstalled)
            throw TestWindowError.callbackFailed
          }
        }
      }
      #expect(!bridge.isInstalled)
      #expect(!bridge.enqueueForTesting("cold://late"))
    }
  #endif
}
