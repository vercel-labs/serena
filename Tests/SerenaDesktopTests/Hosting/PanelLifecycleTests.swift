import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

private struct MenuBarOnlyDaemonApp: App {
  var body: some Scene {
    MenuBarExtra(
      "QuietDaemon",
      id: "daemon-tray",
      systemImage: "waveform",
      menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")]
    )
    .daemonMode()
  }
}

private struct ShortcutRegisteringView: View {
  @Environment(\.globalShortcuts) private var shortcuts
  let onTriggered: @Sendable () -> Void

  var body: some View {
    Text("Shortcut View")
      .onAppear {
        _ = shortcuts.register(
          id: "view-hotkey",
          shortcut: GlobalShortcut(key: .k, modifiers: [.meta])
        ) { ev in
          if case .pressed = ev { onTriggered() }
        }
      }
  }
}

private struct ViewRegisteredShortcutApp: App {
  let onTriggered: @Sendable () -> Void

  init() { self.onTriggered = {} }
  init(onTriggered: @escaping @Sendable () -> Void) { self.onTriggered = onTriggered }

  var body: some Scene {
    Window("Main", id: "main", width: 320, height: 200) {
      ShortcutRegisteringView(onTriggered: onTriggered)
    }
  }
}

private struct SinglePanelDaemonApp: App {
  var body: some Scene {
    OverlayPanel(
      "Palette",
      id: "palette",
      width: 400,
      height: 160,
      overlaySpec: .commandPalette,
      initiallyVisible: true
    ) {
      Text("Palette")
    }
    MenuBarExtra(
      "PaletteTray",
      id: "palette-tray",
      menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")],
      panelID: "palette"
    )
    .daemonMode()
  }
}

private struct ClampedFitHeightApp: App {
  var body: some Scene {
    OverlayPanel(
      "Clamped",
      id: "clamped",
      width: 400,
      height: 120,
      contentSizing: .fitHeight,
      initiallyVisible: true
    ) {
      VStack(spacing: 0) {
        ForEach(0..<5, id: \.self) { idx in
          Text("Row \(idx)").frame(width: 400, height: 50)
        }
      }
    }
    .windowMinSize(width: 400, height: 80)
    .windowMaxSize(width: 400, height: 400)
  }
}

@Suite("Panel lifecycle, shortcuts and content sizing")
struct PanelLifecycleTests {
  @Test(
    "Blocker 4: Registering a shortcut via @Environment(\\.globalShortcuts) from @AppActor works")
  func environmentGlobalShortcutsRegistersFromAppActor() async throws {
    let shortcutDriver = MockGlobalShortcutDriver()
    let controller = DesktopAppController()
    let fired = Mutex(false)

    _ = try await runOffCooperativePool(name: "test.p36.reg.shortcuts") {
      try DesktopAppLauncher.run(
        makeApp: { ViewRegisteredShortcutApp { fired.withLock { $0 = true } } },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { shortcutDriver }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          try #require(await waitUntilDesktopCondition { !shortcutDriver.registeredChords.isEmpty })
          let nativeID = try #require(shortcutDriver.registeredChords.keys.first)
          shortcutDriver.injectNativeEvent(.chordDown(nativeID: nativeID, timestamp: 1.0))
          shortcutDriver.injectNativeEvent(.chordUp(nativeID: nativeID, timestamp: 1.1))
          try #require(await waitUntilDesktopCondition { fired.withLock { $0 } })
          controller.requestStop()
        }
      )
    }
    #expect(!shortcutDriver.registeredChords.isEmpty || fired.withLock { $0 })
    #expect(fired.withLock { $0 })
  }

  @Test(
    "Blocker 6A: MenuBarExtra-only .daemonMode() launches with 0 initial windows & quits via tray")
  func menuBarOnlyDaemonLaunchesWithZeroWindows() async throws {
    let trayDriver = MockSystemTrayDriver()
    let controller = DesktopAppController()
    let readyCount = Mutex<Int>(-1)

    let stats = try await runOffCooperativePool(name: "test.p36.reg.menubarDaemon") {
      try DesktopAppLauncher.run(
        makeApp: { MenuBarOnlyDaemonApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { trayDriver },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { handles in
          readyCount.withLock { $0 = handles.count }
          try #require(trayDriver.installedItems["daemon-tray"] != nil)
          #expect(!controller.isStopRequested)
          trayDriver.simulateMenuSelection(itemID: "daemon-tray", menuItemID: "quit")
        }
      )
    }
    #expect(readyCount.withLock { $0 } == 0)
    #expect(stats.windowsOpened == 0)
    #expect(controller.isStopRequested)
    #expect(trayDriver.shutdownCount == 1)
  }

  @Test("Blocker 6B: Closing a visible OverlayPanel resets visibility so toggle/tray re-opens it")
  func closingVisiblePanelAllowsSubsequentToggleToReopen() async throws {
    let trayDriver = MockSystemTrayDriver()
    let controller = DesktopAppController()
    let hosts = Mutex<[Phase36OverlayMockHost]>([])

    let stats = try await runOffCooperativePool(name: "test.p36.reg.panelReopen") {
      try DesktopAppLauncher.run(
        makeApp: { SinglePanelDaemonApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { trayDriver },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let host = Phase36OverlayMockHost(config: config)
          hosts.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          try #require(handles.count == 1)
          let panel = handles[0]
          try #require(panel.host.windowState.isVisible)
          controller.requestClose(windowID: panel.windowID)
          // Tray events are pumped before pending close requests. Wait for actual teardown.
          try #require(await waitUntilDesktopCondition { !panel.host.windowState.isOpen })
          #expect(!controller.isStopRequested)
          trayDriver.simulateClick(itemID: "palette-tray")
          let reopened = await waitUntilDesktopCondition {
            let replacement = hosts.withLock { $0.count == 2 ? $0.last : nil }
            return replacement?.visibilityHistory.last == true
          }
          try #require(reopened)
          trayDriver.simulateMenuSelection(itemID: "palette-tray", menuItemID: "quit")
        }
      )
    }
    #expect(controller.isStopRequested)
    #expect(hosts.withLock { $0.count } == 2)
    #expect(stats.windowsOpened == 2)
  }

  @Test("Blocker 8: Clamped OS setFrame does not cause infinite ContentSizing resize ping-pong")
  func contentSizingClampedHostStabilizesWithoutPingPong() async throws {
    let clampedHostBox = Mutex<Phase36OverlayMockHost?>(nil)
    let controller = DesktopAppController()

    _ = try await runOffCooperativePool(name: "test.p36.reg.clamped") {
      try DesktopAppLauncher.run(
        makeApp: { ClampedFitHeightApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: true,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let host = Phase36OverlayMockHost(config: config, maxClampedHeight: 180.0)
          clampedHostBox.withLock { $0 = host }
          return host
        },
        onWindowsReady: { handles in
          let panel = try #require(handles.first)
          let clamped = await waitUntilDesktopCondition {
            await panel.appHost.environment.viewportSize.y == 180
          }
          try #require(clamped)
          // Exercise successive layout passes at the clamped size, even on a slow host.
          for _ in 0..<3 {
            let before = await panel.appHost.session.commitCount
            panel.host.enqueueSynthetic(.resize(width: 400, height: 180))
            let committed = await waitUntilDesktopCondition {
              await panel.appHost.session.commitCount > before
            }
            try #require(committed)
          }
          controller.requestStop()
        }
      )
    }
    let host = try #require(clampedHostBox.withLock { $0 })
    #expect(host.windowState.height == 180)
    let setFrameCalls = host.frameHistory.count
    #expect(setFrameCalls >= 1 && setFrameCalls <= 2)
  }
}
