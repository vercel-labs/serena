import SerenaAccessKit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("DesktopAppLauncher & Multi-Window Loop", .serialized)
struct DesktopWindowLoopTests {
  @Test("Single window renders initial frame, parks idle, dispatches input, and stops cleanly")
  func singleWindowLifecycleAndIdleZeroWakeups() async throws {
    let mockBox = Mutex<MockDesktopWindowHost?>(nil)
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false,
      visible: false,
      enableAccessibility: false, useMockLaunchContext: true
    )

    let stats = try await runOffCooperativePool(name: "test.desktop.single") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() },
        options: options,
        controller: controller,
        windowFactory: { cfg in
          let mock = MockDesktopWindowHost(config: cfg)
          mockBox.withLock { $0 = mock }
          return mock
        },
        onWindowsReady: { handles in
          #expect(handles.count == 1)
          let handle = handles[0]
          let mock = try #require(mockBox.withLock { $0 })

          let enteredWait = await waitUntilDesktopCondition { mock.sawNegativeTimeoutWait }
          #expect(enteredWait)
          let waitsWhileIdleStart = mock.waitCallCount
          try? await Task.sleep(for: .milliseconds(40))
          #expect(mock.waitCallCount == waitsWhileIdleStart)

          let presentedBefore = mock.presentCount
          #expect(await clickDesktopButton(key: "tap-btn", handle: handle))
          let updated = await waitUntilDesktopCondition {
            let tree = await handle.appHost.semanticTree
            return tree.nodes.values.contains { $0.key == "tap-label" && $0.label == "Clicks: 1" }
              && mock.presentCount > presentedBefore
          }
          #expect(updated)

          controller.requestStop()
        }
      )
    }

    let mock = try #require(mockBox.withLock { $0 })
    #expect(stats.windowsOpened == 1)
    #expect(stats.framesPresented >= 2)
    #expect(stats.eventsDispatched >= 2)
    #expect(stats.idleWaits >= 1)
    #expect(stats.videoDriver == "mock")
    #expect(mock.closeCount == 1)
  }

  @Test("Multi-window routes per-window input, isolates Window 1 close, and tears down in reverse")
  func multiWindowIsolationAndReverseTeardown() async throws {
    let sharedWake = SharedMockQueueWake()
    let teardownLog = Mutex<[String]>([])
    let hostsByTitle = Mutex<[String: MockDesktopWindowHost]>([:])
    let drivers = Mutex<[AccessKitLiveDriver]>([])
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false, visible: false, enableAccessibility: true,
      useMockLaunchContext: true
    )

    let stats = try await runOffCooperativePool(name: "test.desktop.multi") {
      try DesktopAppLauncher.run(
        makeApp: { MultiWindowLoopApp() },
        options: options,
        controller: controller,
        windowFactory: { cfg in
          let title = cfg.title
          let mock = MockDesktopWindowHost(config: cfg, sharedWake: sharedWake) {
            teardownLog.withLock { $0.append("close:\(title)") }
          }
          hostsByTitle.withLock { $0[title] = mock }
          return mock
        },
        accessKitDriverFactory: {
          let driver = AccessKitLiveDriver(candidatePaths: [])
          drivers.withLock { $0.append(driver) }
          return driver
        },
        onWindowsReady: { handles in
          try await Self.driveMultiWindowScenario(
            handles: handles,
            hostsByTitle: hostsByTitle,
            teardownLog: teardownLog,
            controller: controller
          )
        }
      )
    }

    let mock1 = try #require(hostsByTitle.withLock { $0["Primary"] })
    let mock2 = try #require(hostsByTitle.withLock { $0["Inspector"] })
    #expect(stats.windowsOpened == 2)
    #expect(stats.framesPresented >= 5)
    #expect(stats.eventsDispatched >= 7)
    #expect(mock1.closeCount == 1)
    #expect(mock2.closeCount == 1)
    #expect(teardownLog.withLock { $0 } == ["close:Primary", "callback-done", "close:Inspector"])
    #expect(drivers.withLock { $0.count } == 2)
  }

  private static func driveMultiWindowScenario(
    handles: [DesktopWindowHandle],
    hostsByTitle: borrowing Mutex<[String: MockDesktopWindowHost]>,
    teardownLog: borrowing Mutex<[String]>,
    controller: DesktopAppController
  ) async throws {
    #expect(handles.count == 2)
    let win1 = handles[0]
    let win2 = handles[1]
    #expect(win1.windowID == "primary")
    #expect(win2.windowID == "inspector")

    let mock1 = try #require(hostsByTitle.withLock { $0["Primary"] })
    let mock2 = try #require(hostsByTitle.withLock { $0["Inspector"] })
    #expect(await win1.appHost.environment.colorScheme == .light)
    #expect(await win2.appHost.environment.colorScheme == .dark)

    let mock1BeforeClick = mock1.presentCount
    #expect(await clickDesktopButton(key: "primary-btn", handle: win1))
    #expect(await Self.waitForLabel(in: win1, key: "primary-label", expected: "Clicks: 1"))
    #expect(await waitUntilDesktopCondition { mock1.presentCount > mock1BeforeClick })
    #expect(await Self.waitForLabel(in: win2, key: "inspector-label", expected: "Clicks: 0"))

    let mock2BeforeFirst = mock2.presentCount
    #expect(await clickDesktopButton(key: "inspector-btn", handle: win2))
    #expect(await Self.waitForLabel(in: win2, key: "inspector-label", expected: "Clicks: 1"))
    #expect(await waitUntilDesktopCondition { mock2.presentCount > mock2BeforeFirst })

    mock1.enqueueSynthetic(.closeRequested)
    #expect(await waitUntilDesktopCondition { mock1.closeCount == 1 })
    #expect(mock2.closeCount == 0)
    #expect(mock2.windowState.isOpen)
    #expect(!(await win1.appHost.hasAttachedWindowSurface))

    let mock2BeforeSecond = mock2.presentCount
    #expect(await clickDesktopButton(key: "inspector-btn", handle: win2))
    #expect(await Self.waitForLabel(in: win2, key: "inspector-label", expected: "Clicks: 2"))
    #expect(await waitUntilDesktopCondition { mock2.presentCount > mock2BeforeSecond })

    teardownLog.withLock { $0.append("callback-done") }
    controller.requestStop()
  }

  private static func waitForLabel(
    in handle: DesktopWindowHandle,
    key: String,
    expected: String
  ) async -> Bool {
    await waitUntilDesktopCondition {
      let tree = await handle.appHost.semanticTree
      return tree.nodes.values.contains { $0.key == key && $0.label == expected }
    }
  }

  @Test("Duplicate default window IDs disambiguate and requestClose closes a specific window")
  func duplicateWindowIDsAndControllerRequestClose() async throws {
    let hosts = Mutex<[MockDesktopWindowHost]>([])
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false, visible: false, enableAccessibility: false,
      useMockLaunchContext: true
    )

    let stats = try await runOffCooperativePool(name: "test.desktop.dupid") {
      try DesktopAppLauncher.run(
        makeApp: { DuplicateIDWindowsApp() },
        options: options,
        controller: controller,
        windowFactory: { cfg in
          let mock = MockDesktopWindowHost(config: cfg)
          hosts.withLock { $0.append(mock) }
          return mock
        },
        onWindowsReady: { handles in
          #expect(handles.map(\.windowID) == ["main", "main#2"])
          controller.requestClose(windowID: "main#2")
          let allHosts = hosts.withLock { $0 }
          let closedSecond = await waitUntilDesktopCondition { allHosts[1].closeCount == 1 }
          #expect(closedSecond)
          #expect(allHosts[0].closeCount == 0)
          controller.requestClose(windowID: "main")
        }
      )
    }

    #expect(stats.windowsOpened == 2)
    let allHosts = hosts.withLock { $0 }
    #expect(allHosts[0].closeCount == 1)
    #expect(allHosts[1].closeCount == 1)
  }

  @Test("3-window BufferedMultiWindowHost drains peers without pollEvents or event stranding")
  func threeWindowBufferedPeerDrainPreventsStranding() async throws {
    let osQueue = SharedBufferedOSQueue()
    let hostsByTitle = Mutex<[String: BufferedMockWindowHost]>([:])
    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false, visible: false, enableAccessibility: false,
      useMockLaunchContext: true
    )

    let stats = try await runOffCooperativePool(name: "test.desktop.3win") {
      try DesktopAppLauncher.run(
        makeApp: { ThreeWindowLoopApp() },
        options: options,
        controller: controller,
        windowFactory: { cfg in
          let maxDrain: Int? = cfg.title == "W1" ? 1 : nil
          let mock = BufferedMockWindowHost(
            config: cfg, queue: osQueue, maxDrainPerCall: maxDrain
          )
          hostsByTitle.withLock { $0[cfg.title] = mock }
          return mock
        },
        onWindowsReady: { handles in
          try await Self.driveThreeWindowBufferedScenario(
            handles: handles, osQueue: osQueue, hostsByTitle: hostsByTitle, controller: controller
          )
        }
      )
    }

    let mock0 = try #require(hostsByTitle.withLock { $0["W0"] })
    let mock1 = try #require(hostsByTitle.withLock { $0["W1"] })
    let mock2 = try #require(hostsByTitle.withLock { $0["W2"] })
    #expect(stats.windowsOpened == 3)
    #expect(mock0.sawZeroTimeoutWait)
    #expect(mock1.pollEventsCallCount == 0)
    #expect(mock2.pollEventsCallCount == 0)
    #expect(mock1.drainBufferedCallCount >= 2)
    #expect(mock2.drainBufferedCallCount >= 1)
    #expect(mock0.closeCount == 1 && mock1.closeCount == 1 && mock2.closeCount == 1)
  }

  private static func driveThreeWindowBufferedScenario(
    handles: [DesktopWindowHandle],
    osQueue: SharedBufferedOSQueue,
    hostsByTitle: borrowing Mutex<[String: BufferedMockWindowHost]>,
    controller: DesktopAppController
  ) async throws {
    #expect(handles.count == 3)
    let mock0 = try #require(hostsByTitle.withLock { $0["W0"] })
    #expect(await waitUntilDesktopCondition { mock0.sawNegativeTimeoutWait })

    let rect1 = try #require(await handles[1].appHost.explainLayout(key: "w1-btn")?.finalRect)
    let pt1 = SIMD2(rect1.x + rect1.width * 0.5, rect1.y + rect1.height * 0.5)
    let rect2 = try #require(await handles[2].appHost.explainLayout(key: "w2-btn")?.finalRect)
    let pt2 = SIMD2(rect2.x + rect2.width * 0.5, rect2.y + rect2.height * 0.5)

    // W1 drains 1 buffered event per tick, so posting a 2-event click to W1 alongside W2's click
    // leaves W1.hasBufferedEvents == true after the first drain, proving Thread 0 passes timeout 0
    // rather than stranding W1's pointer-up across waitEvents(-1).
    osQueue.postOSEvent(
      .pointer(PointerEvent(position: pt1, button: .primary, phase: .down)),
      toTitle: "W1", wakePrimaryTitle: "W0"
    )
    osQueue.postOSEvent(
      .pointer(PointerEvent(position: pt1, button: .primary, phase: .up)),
      toTitle: "W1", wakePrimaryTitle: "W0"
    )
    osQueue.postOSEvent(
      .pointer(PointerEvent(position: pt2, button: .primary, phase: .down)),
      toTitle: "W2", wakePrimaryTitle: "W0"
    )
    osQueue.postOSEvent(
      .pointer(PointerEvent(position: pt2, button: .primary, phase: .up)),
      toTitle: "W2", wakePrimaryTitle: "W0"
    )

    #expect(await Self.waitForLabel(in: handles[1], key: "w1-label", expected: "Clicks: 1"))
    #expect(await Self.waitForLabel(in: handles[2], key: "w2-label", expected: "Clicks: 1"))
    controller.requestStop()
  }
}
