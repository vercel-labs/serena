import SerenaA11y
import SerenaAccessKit
import SerenaCore
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

@Suite("Desktop AccessKit window ownership")
struct AccessKitWindowLoopTests {
  private final class Session: Sendable {
    let controller = DesktopAppController()
    let drivers = Mutex<[AccessKitLiveDriver]>([])
    let wake = SharedMockQueueWake()
    let closes = Mutex<[String]>([])
    let opened = Atomic<Int>(0)

    func window(_ config: WindowConfig) -> MockDesktopWindowHost {
      let index = opened.wrappingAdd(1, ordering: .relaxed).oldValue
      return MockDesktopWindowHost(config: config, sharedWake: wake) { [self] in
        let driver = drivers.withLock { $0[index] }
        #expect(!driver.isAttachedToNativeAdapter)
        #expect(!driver.hasActionCallback)
        closes.withLock { $0.append(config.title) }
      }
    }

    func makeDriver() -> AccessKitLiveDriver {
      let driver = AccessKitLiveDriver(candidatePaths: [])
      drivers.withLock { $0.append(driver) }
      return driver
    }
  }

  @Test("Announcements reach one live region and never replace app semantics")
  func announcements() throws {
    let host = MockDesktopWindowHost(config: WindowConfig(visible: true))
    let driver = AccessKitLiveDriver(candidatePaths: [])
    let bridge = DesktopAccessibilityBridge(
      driver: driver, ownsDriver: true, wakeHandle: host.wakeHandle)
    let stats = DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "dummy")
    defer { bridge.teardown(recording: stats) }
    let mailbox = AccessibilityAnnouncement.Mailbox {}
    let id = SemanticNodeID(UInt64.max)
    let tree = SemanticTree(rootID: id, nodeList: [SemanticNode(id: id, role: .button)])
    #expect(bridge.install(on: host, tree: tree))
    AccessibilityAnnouncement.post("", priority: .low)
    AccessibilityAnnouncement.post("Bad\0text")
    AccessibilityAnnouncement.post("Ready", priority: .high)
    let announcements = mailbox.drain()
    #expect(announcements.count == 1)
    let item = try #require(announcements.first)
    for _ in 0..<2 {
      let before = try #require(bridge.submittedSnapshot)
      bridge.announce(item)
      let after = try #require(bridge.submittedSnapshot)
      #expect(after.sequence > before.sequence)
      #expect(after.tree.nodes.count == 3)
      #expect(after.tree.nodes[id]?.role == .button)
      let live = try #require(after.tree.nodes.values.first { $0.liveRegion == .assertive })
      #expect(live.label == "Ready")
      #expect(after.tree.nodes[after.tree.rootID]?.children.contains(live.id) == true)
    }
    #expect(bridge.submit(tree))
    #expect(bridge.submittedSnapshot?.tree.nodes.count == 2)
  }

  @Test("Unix panels retire their mailbox on hide and accept actions again on reveal")
  func unixVisibility() {
    let host = MockDesktopWindowHost(config: WindowConfig(visible: true), videoDriverName: "x11")
    let driver = AccessKitLiveDriver(candidatePaths: [])
    let bridge = DesktopAccessibilityBridge(
      driver: driver, ownsDriver: true, wakeHandle: host.wakeHandle
    )
    let stats = DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "x11")
    defer { bridge.teardown(recording: stats) }
    let tree = SemanticTree(rootID: 1, nodeList: [SemanticNode(id: 1, role: .button)])
    #expect(bridge.install(on: host, tree: tree))
    #expect(driver.dispatchRawAction(code: 0, targetID: 1))
    var window = host.windowState
    window.isVisible = false
    bridge.updateWindow(host, window: window)
    #expect(!driver.dispatchRawAction(code: 0, targetID: 1))
    #expect(bridge.drainPendingActions().isEmpty)
    window.isVisible = true
    bridge.updateWindow(host, window: window)
    #expect(bridge.drainPendingActions().isEmpty)
    #expect(driver.dispatchRawAction(code: 0, targetID: 1))
    #expect(bridge.drainPendingActions() == [.init(targetID: 1, action: .press)])
  }

  @Test("Native codes cross the app channel only for the owning live window")
  func roundTripAndReopen() async throws {
    let session = Session()
    let app = await MultiWindowLoopApp()
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { app },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: true,
          maxDurationSeconds: 20, useMockLaunchContext: true
        ),
        controller: session.controller, windowFactory: { session.window($0) },
        accessKitDriverFactory: { session.makeDriver() },
        onWindowsReady: { handles in
          defer { session.controller.requestStop() }
          try #require(handles.count == 2)
          try await Self.exercise(session, handles: handles, app: app)
        }
      )
    }
    #expect(stats.windowsOpened == 3)
    #expect(stats.a11yActionsDispatched == 3)
    #expect(stats.a11yUpdatesSubmitted >= 4)
    #expect(stats.a11yHeadlessDeliveries == stats.a11yUpdatesSubmitted)
    #expect(stats.a11yNativeDeliveries == 0)
    #expect(session.closes.withLock { $0 } == ["Inspector", "Inspector", "Primary"])
    for driver in session.drivers.withLock({ $0 }) {
      #expect(!driver.hasActionCallback)
      driver.close()
    }
  }

  private static func exercise(
    _ session: Session, handles: [DesktopWindowHandle], app: MultiWindowLoopApp
  ) async throws {
    let primary = handles[0]
    let inspector = handles[1]
    let tree = await inspector.appHost.semanticTree
    let button = try #require(tree.node(forKey: "inspector-btn"))
    let driver = session.drivers.withLock { $0[1] }
    let target = button.id.rawValue
    #expect(driver.dispatchRawAction(code: 1, targetID: target))
    #expect(
      await waitUntilDesktopCondition {
        await inspector.appHost.semanticTree.focusedID == button.id
      })
    #expect(driver.dispatchRawAction(code: 0, targetID: target))
    #expect(await waitUntilDesktopCondition { await app.inspectorModel.clicks == 1 })
    // The app actor can publish the count before the OS thread submits its semantic tree.
    try #require(
      await waitUntilDesktopCondition {
        let submitted = inspector.submittedAccessibility
        return submitted?.tree.node(forKey: "inspector-label")?.label == "Clicks: 1"
      })
    #expect(await app.primaryModel.clicks == 0)
    session.controller.requestClose(windowID: inspector.windowID)
    try #require(await waitUntilDesktopCondition { !driver.hasActionCallback })
    #expect(!driver.dispatchRawAction(code: 0, targetID: target))
    await primary.appHost.environment.openWindow(id: inspector.windowID)
    try #require(await waitUntilDesktopCondition { session.drivers.withLock { $0.count == 3 } })
    let reopened = session.drivers.withLock { $0[2] }
    try #require(await waitUntilDesktopCondition { reopened.hasActionCallback })
    #expect(!driver.dispatchRawAction(code: 0, targetID: target))
    #expect(reopened.dispatchRawAction(code: 0, targetID: target))
    #expect(await waitUntilDesktopCondition { await app.inspectorModel.clicks == 2 })
    #expect(await app.primaryModel.clicks == 0)
  }
}
