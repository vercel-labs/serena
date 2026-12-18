import Observation
import SerenaAccessKit
import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaRuntime
import Testing

@testable import SerenaUI

private struct ShortcutPanelContent: View {
  @Environment(\.globalShortcuts) private var shortcuts
  @Environment(\.panelController) private var panels

  var body: some View {
    let controller = panels
    let center = shortcuts
    Text("Commands")
      .id("commands")
      .accessibilityLabel("Commands")
      .onAppear {
        _ = center.register(id: "summon", shortcut: .init(key: .space, modifiers: [.meta])) {
          event in
          if case .pressed = event { controller.show(id: "commands") }
        }
      }
  }
}

private struct ShortcutPanelApp: App {
  var body: some Scene {
    OverlayPanel("Commands", id: "commands", width: 240, height: 120) {
      ShortcutPanelContent()
    }
  }
}

@AppActor
@Observable
private final class PanelLabel {
  var value = "First command"
}

private struct MeasuredPanelContent: View {
  let label: PanelLabel

  var body: some View {
    Button("Command") {}
      .id("panel-command")
      .accessibilityLabel(label.value)
      .frame(width: 240, height: 120)
  }
}

private struct MeasuredPanelApp: App {
  let label = PanelLabel()

  var body: some Scene {
    OverlayPanel("Measured", id: "measured", width: 240, height: 120, contentSizing: .fitHeight) {
      MeasuredPanelContent(label: label)
    }
  }
}

@Suite("Hidden panel prewarming", .serialized)
struct HiddenPanelLifecycleTests {
  @Test func shortcutInstalledByHiddenPanelSummonsIt() async throws {
    let driver = MockGlobalShortcutDriver()
    let controller = DesktopAppController()
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { ShortcutPanelApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 120,
          trayDriverFactory: { MockSystemTrayDriver() }, shortcutDriverFactory: { driver },
          useMockLaunchContext: true),
        hooks: DesktopLoopHooks(onBeforeEventLoopStart: { handles, _ in
          let handle = try #require(handles.first)
          try #require(await handle.appHost.session.commitCount > 0)
          #expect(driver.registeredChords.count == 1)
        }),
        controller: controller, windowFactory: { Phase36OverlayMockHost(config: $0) },
        onWindowsReady: { handles in
          defer { controller.requestStop() }
          let handle = try #require(handles.first)
          let mock = try #require(handle.host as? Phase36OverlayMockHost)
          let id = try #require(driver.registeredChords.keys.first)
          #expect(!mock.windowState.isVisible)
          #expect(mock.presentedTimestamps.isEmpty)
          #expect(await handle.appHost.pipeline.renderedFrameCount == 0)
          driver.injectNativeEvent(.chordDown(nativeID: id, timestamp: 0.1))
          driver.injectNativeEvent(.chordUp(nativeID: id, timestamp: 0.2))
          let shown = await waitUntilDesktopCondition(timeoutMilliseconds: 60_000) {
            mock.windowState.isVisible && !mock.presentedTimestamps.isEmpty
          }
          try #require(shown)
        })
    }
    #expect(stats.framesPresented > 0)
  }

  @Test func fitPanelPublishesHiddenSemanticChangesWithoutARevealCommit() async throws {
    let app = await MeasuredPanelApp()
    let controller = DesktopAppController()
    let driver = AccessKitLiveDriver(candidatePaths: [])
    defer { driver.close() }
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { app },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: true, maxDurationSeconds: 120,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }, useMockLaunchContext: true),
        controller: controller, windowFactory: { Phase36OverlayMockHost(config: $0) },
        accessKitDriverFactory: { driver },
        onWindowsReady: { handles in
          defer { controller.requestStop() }
          let handle = try #require(handles.first)
          try await Self.checkReveal(handle, app: app)
        })
    }
    #expect(stats.eventsDispatched == 0)
    #expect(stats.a11yHeadlessDeliveries == stats.a11yUpdatesSubmitted)
  }

  @AppActor
  private static func checkReveal(_ handle: DesktopWindowHandle, app: MeasuredPanelApp) async throws
  {
    let mock = try #require(handle.host as? Phase36OverlayMockHost)
    let host = handle.appHost
    let initial = try #require(handle.submittedAccessibility)
    #expect(initial.tree.nodes[initial.tree.rootID]?.role == .window)
    #expect(initial.tree.node(forKey: "panel-command")?.label == "First command")
    app.label.value = "Updated command"
    // The app actor can already see the new label while its commit is still in transit.
    // Wait for the window owner's adapter to accept that content, not an arbitrary update count.
    let updated = await waitUntilDesktopCondition(timeoutMilliseconds: 60_000) {
      guard let snapshot = handle.submittedAccessibility else { return false }
      return snapshot.sequence > initial.sequence
        && snapshot.tree.node(forKey: "panel-command")?.label == "Updated command"
    }
    try #require(updated)
    let hidden = try #require(handle.submittedAccessibility)
    let commits = host.session.commitCount
    #expect(!mock.windowState.isVisible)
    #expect(mock.presentedTimestamps.isEmpty)
    host.environment.panelController.show(id: "measured")
    let shown = await waitUntilDesktopCondition(timeoutMilliseconds: 60_000) {
      mock.windowState.isVisible && !mock.presentedTimestamps.isEmpty
    }
    try #require(shown)
    let revealed = try #require(handle.submittedAccessibility)
    #expect(revealed.sequence == hidden.sequence)
    #expect(revealed.tree == hidden.tree)
    #expect(revealed.tree.node(forKey: "panel-command")?.label == "Updated command")
    #expect(host.session.commitCount == commits)
    #expect(host.semanticTree.node(forKey: "panel-command")?.label == "Updated command")
  }
}
