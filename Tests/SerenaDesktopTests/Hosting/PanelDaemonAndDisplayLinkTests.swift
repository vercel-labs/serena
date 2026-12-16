import Observation
import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif os(Windows)
  import WinSDK
#endif

/// Mock `LiveWindowHost` recording panel/overlay/frame/visibility/timestamp mutations.
internal final class Phase36OverlayMockHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var queue: [HostEvent] = []
    var pendingWake = false
    var frameHistory: [LayoutRect] = []
    var visibilityHistory: [Bool] = []
    var inputRegionHistory: [[LayoutRect]] = []
    var overlaySpecs: [OverlaySpec] = []
    var materials: [(BehindWindowMaterial, Float)] = []
    var presentedTimestamps: [Double] = []
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: Phase36OverlayMockHost?
    func wake() { owner?.signalWake() }
  }

  let videoDriverName = "mock-p36"
  let initialConfig: WindowConfig
  let maxClampedHeight: Float?
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()

  init(config: WindowConfig, maxClampedHeight: Float? = nil) {
    self.initialConfig = config
    self.maxClampedHeight = maxClampedHeight
    self.state = Mutex(State(windowState: WindowState(config: config)))
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }

  var frameHistory: [LayoutRect] { state.withLock { $0.frameHistory } }
  var visibilityHistory: [Bool] { state.withLock { $0.visibilityHistory } }
  var overlaySpecs: [OverlaySpec] { state.withLock { $0.overlaySpecs } }
  var materials: [(BehindWindowMaterial, Float)] { state.withLock { $0.materials } }
  var presentedTimestamps: [Double] { state.withLock { $0.presentedTimestamps } }

  func signalWake() { state.withLock { $0.pendingWake = true } }

  func pollEvents() -> [HostEvent] { drainLocked() }

  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    if timeoutMilliseconds == 0 { return drainLocked() }
    let clock = ContinuousClock()
    let deadline: ContinuousClock.Instant? =
      timeoutMilliseconds > 0
      ? clock.now.advanced(by: .milliseconds(Int(timeoutMilliseconds))) : nil
    while true {
      let ready = state.withLock {
        !$0.windowState.isOpen || !$0.queue.isEmpty || $0.pendingWake
      }
      if ready { return drainLocked() }
      if let deadline, clock.now >= deadline { return [] }
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = usleep(1_000)
      #elseif os(Windows)
        Sleep(1)
      #endif
    }
  }

  func enqueueSynthetic(_ event: HostEvent) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.queue.append(event)
      current.pendingWake = true
    }
  }

  func present(framebuffer: HostFramebuffer) {
    state.withLock { current in
      current.presentedTimestamps.append(framebuffer.timestamp)
      current.windowState.needsRedraw = false
    }
  }

  func requestRedraw() {
    state.withLock { current in
      current.windowState.needsRedraw = true
      current.pendingWake = true
    }
  }

  func close() {
    state.withLock { current in
      current.windowState.isOpen = false
      current.pendingWake = true
    }
  }

  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }

  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}

  func setFrame(_ frame: LayoutRect) {
    let appliedHeight = maxClampedHeight.map { min(frame.height, $0) } ?? frame.height
    state.withLock { current in
      current.frameHistory.append(frame)
      current.windowState.frameOrigin = SIMD2(frame.x, frame.y)
      current.windowState.width = frame.width
      current.windowState.height = appliedHeight
      current.queue.append(.resize(width: frame.width, height: appliedHeight))
      current.pendingWake = true
    }
  }

  func setVisible(_ visible: Bool) {
    state.withLock { current in
      current.visibilityHistory.append(visible)
      current.windowState.isVisible = visible
      current.pendingWake = true
    }
  }

  func setInputRegions(_ regions: [LayoutRect]) {
    state.withLock { $0.inputRegionHistory.append(regions) }
  }

  func setOverlaySpec(_ spec: OverlaySpec) {
    state.withLock { current in
      current.overlaySpecs.append(spec)
      current.windowState.overlaySpec = spec
    }
  }

  func setBehindWindowMaterial(
    _ material: BehindWindowMaterial, cornerRadius: Float, mask: BackdropMask?, transparent: Bool
  ) -> Bool {
    state.withLock { $0.materials.append((material, cornerRadius)) }
    return true
  }

  func windowFrame() -> LayoutRect {
    state.withLock { $0.windowState.frame }
  }

  private func drainLocked() -> [HostEvent] {
    state.withLock { current in
      current.pendingWake = false
      guard !current.queue.isEmpty else { return [] }
      var drained: [HostEvent] = []
      swap(&drained, &current.queue)
      for ev in drained {
        if case .resize(let w, let h) = ev {
          current.windowState.width = w
          current.windowState.height = h
        } else if case .closeRequested = ev {
          current.windowState.hasPendingCloseRequest = true
        }
      }
      return drained
    }
  }
}

@AppActor
@Observable
private final class FitHeightModel {
  var rowCount: Int = 2
}

private struct FitHeightContentView: View {
  let model: FitHeightModel

  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<model.rowCount, id: \.self) { idx in
        Text("Item \(idx)")
          .frame(width: 480, height: 50)
      }
    }
  }
}

private struct FitHeightPanelApp: App {
  let model: FitHeightModel

  init() {
    self.model = FitHeightModel()
  }

  init(model: FitHeightModel) {
    self.model = model
  }

  var body: some Scene {
    OverlayPanel(
      "Launcher",
      id: "launcher",
      width: 480,
      height: 120,
      overlaySpec: .commandPalette,
      behindWindowMaterial: .hudWindow,
      contentSizing: .fitHeight,
      initiallyVisible: false
    ) {
      FitHeightContentView(model: model)
    }
    .windowMinSize(width: 480, height: 80)
    .windowMaxSize(width: 480, height: 500)
  }
}

private struct DaemonMenuBarApp: App {
  var body: some Scene {
    Window("Main", id: "main", width: 400, height: 300) {
      Text("Main Window")
    }
    OverlayPanel(
      "Quick Pill",
      id: "pill",
      width: 320,
      height: 80,
      overlaySpec: .floatingHUD,
      initiallyVisible: false
    ) {
      Text("Voice Pill")
    }
    MenuBarExtra(
      "Serena",
      id: "tray",
      systemImage: "waveform",
      menuItems: [
        SystemTrayMenuItem(id: "quit", title: "Quit")
      ],
      panelID: "pill"
    )
    .daemonMode()
  }
}

@Suite("OverlayPanel, ContentSizing, Daemon Mode, & 120 Hz DisplayLink UI")
struct PanelDaemonAndDisplayLinkTests {
  @Test("ABI & memory layout budgets hold for panel environment keys")
  func memoryLayoutInvariants() {
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test(
    "OverlayPanel lowers descriptor & prewarms hidden host, then ContentSizing.fitHeight resizes"
  )
  func overlayPanelPrewarmAndFitHeightResize() async throws {
    let modelBox = Mutex<FitHeightModel?>(nil)
    let hostsBox = Mutex<[Phase36OverlayMockHost]>([])
    let controller = DesktopAppController()
    let pacer = DisplayLinkPacer(
      initialEnvironment: DisplayEnvironmentInfo(maxRefreshHz: 120.0),
      useNativeDisplayLink: false
    )

    let stats = try await runOffCooperativePool(name: "test.p36.fitHeight") {
      try DesktopAppLauncher.run(
        makeApp: {
          let m = FitHeightModel()
          modelBox.withLock { $0 = m }
          return FitHeightPanelApp(model: m)
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { MockGlobalShortcutDriver() },
          displayLinkPacerFactory: { _ in pacer }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let host = Phase36OverlayMockHost(config: config)
          hostsBox.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          let handle = try #require(handles.first)
          let mock = try #require(handle.host as? Phase36OverlayMockHost)
          #expect(mock.initialConfig.transparent)
          #expect(!mock.initialConfig.decorations)
          #expect(mock.overlaySpecs.first?.behindWindowMaterial == .hudWindow)
          #expect(mock.visibilityHistory.contains(false))

          let model = try #require(modelBox.withLock { $0 })
          try await Self.checkPanelHandoff(handle: handle, mock: mock, model: model)
          controller.requestStop()
        }
      )
    }

    let mock = try #require(hostsBox.withLock { $0.first })
    #expect(stats.windowsOpened == 1)
    #expect(stats.framesPresented >= 2)
    #expect(mock.frameHistory.contains { abs($0.height - 250.0) <= 1.0 })
    let timestamps = mock.presentedTimestamps
    try #require(timestamps.count >= 2)
    for idx in 1..<timestamps.count {
      #expect(timestamps[idx] > timestamps[idx - 1])
    }
  }

  @AppActor
  private static func checkPanelHandoff(
    handle: DesktopWindowHandle, mock: Phase36OverlayMockHost, model: FitHeightModel
  ) async throws {
    let prewarmed = await waitUntilDesktopCondition {
      guard abs(mock.windowFrame().height - 100) <= 1 else { return false }
      return await abs(handle.appHost.environment.viewportSize.y - 100) <= 1
    }
    try #require(prewarmed)
    model.rowCount = 5
    let resized = await waitUntilDesktopCondition {
      guard mock.frameHistory.contains(where: { abs($0.height - 250) <= 1 }),
        abs(mock.windowFrame().height - 250) <= 1
      else { return false }
      return await abs(handle.appHost.environment.viewportSize.y - 250) <= 1
    }
    try #require(resized)
    #expect(!mock.windowState.isVisible)
    #expect(mock.presentedTimestamps.isEmpty)
    #expect(await handle.appHost.pipeline.renderedFrameCount == 0)

    handle.appHost.environment.panelController.show(id: "launcher")
    let shown = await waitUntilDesktopCondition {
      mock.windowState.isVisible && !mock.presentedTimestamps.isEmpty
    }
    try #require(shown)
    #expect(abs(handle.appHost.environment.viewportSize.y - 250) <= 1)
    #expect(handle.appHost.environment.displayRefreshHz == 120)
    let firstCount = mock.presentedTimestamps.count
    model.rowCount = 6
    let presented = await waitUntilDesktopCondition {
      guard mock.presentedTimestamps.count > firstCount, abs(mock.windowFrame().height - 300) <= 1
      else { return false }
      return await abs(handle.appHost.environment.viewportSize.y - 300) <= 1
    }
    try #require(presented)
  }

  @Test(
    "MenuBarExtra + daemonMode stays alive with 0 windows, summons via tray/shortcut, & quits"
  )
  func windowlessDaemonModeTrayAndShortcutSummon() async throws {
    let trayDriver = MockSystemTrayDriver()
    let shortcutDriver = MockGlobalShortcutDriver()
    let hostsByTitle = Mutex<[String: Phase36OverlayMockHost]>([:])
    let controller = DesktopAppController()
    let shortcutFired = Mutex(false)

    let stats = try await runOffCooperativePool(name: "test.p36.daemon") {
      try DesktopAppLauncher.run(
        makeApp: { DaemonMenuBarApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 30.0,
          trayDriverFactory: { trayDriver },
          shortcutDriverFactory: { shortcutDriver },
          onShortcutCenterReady: { center in
            _ = center.register(
              id: "summon", shortcut: GlobalShortcut(key: .space, modifiers: [.meta])
            ) { ev in
              if case .pressed = ev {
                shortcutFired.withLock { $0 = true }
              }
            }
          }, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let host = Phase36OverlayMockHost(config: config)
          hostsByTitle.withLock { $0[config.title] = host }
          return host
        },
        onWindowsReady: { handles in
          try #require(handles.count == 2)
          for handle in handles { controller.requestClose(windowID: handle.windowID) }
          let windowless = await waitUntilDesktopCondition {
            handles.allSatisfy { !$0.host.windowState.isOpen }
          }
          try #require(windowless)
          #expect(!controller.isStopRequested)

          // Deliver the shortcut while the daemon still has no windows.
          let nativeID = try #require(shortcutDriver.registeredChords.keys.first)
          shortcutDriver.injectNativeEvent(.chordDown(nativeID: nativeID, timestamp: 0.5))
          shortcutDriver.injectNativeEvent(.chordUp(nativeID: nativeID, timestamp: 0.6))
          try #require(await waitUntilDesktopCondition { shortcutFired.withLock { $0 } })

          trayDriver.simulateClick(itemID: "tray")
          let summoned = await waitUntilDesktopCondition {
            let pillHost = hostsByTitle.withLock { $0["Quick Pill"] }
            return pillHost?.windowState.isOpen == true && pillHost?.windowState.isVisible == true
          }
          try #require(summoned)
          // Explicit quit via tray menu item cleanly exits the daemon loop.
          trayDriver.simulateMenuSelection(itemID: "tray", menuItemID: "quit")
        }
      )
    }

    #expect(controller.isStopRequested)
    #expect(shortcutFired.withLock { $0 })
    #expect(stats.windowsOpened >= 3)
    #expect(trayDriver.shutdownCount == 1)
    #expect(shortcutDriver.shutdownCount == 1)
  }

  @Test(
    "TimelineView(.animation) honors 120 Hz displayRefreshHz cadence instead of hardcoded 60 Hz"
  )
  func timelineViewHonors120HzDisplayCadence() {
    let schedule = AnimationTimelineSchedule()
    let start = Date(timeIntervalSinceReferenceDate: 1_000.0)

    var env120 = EnvironmentValues()
    env120.displayRefreshHz = 120.0
    let step120: Double = EnvironmentValues.$current.withValue(env120) {
      var iter = schedule.entries(from: start, mode: .normal).makeIterator()
      let d0 = iter.next()!
      let d1 = iter.next()!
      return d1.timeIntervalSince(d0)
    }
    #expect(abs(step120 - (1.0 / 120.0)) < 1e-6)

    let stepReduced = schedule.effectiveInterval(for: .lowFrequency, displayRefreshHz: 120.0)
    #expect(stepReduced >= 1.0)
  }
}
