import SerenaAccessKit
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

@Suite("Desktop window reveal and ownership")
struct DesktopRevealTests {
  private final class Windows: Sendable {
    let drivers = Mutex<[AccessKitLiveDriver]>([])
    let handles = Mutex<[DesktopWindowHandle]>([])
    let closeOrder = Mutex<[String]>([])
    let controller = DesktopAppController()
    let shared = SharedMockQueueWake()

    func makeHost(_ config: WindowConfig) -> MockDesktopWindowHost {
      MockDesktopWindowHost(config: config, videoDriverName: "x11", sharedWake: shared) {
        [weak self] in
        self?.closeOrder.withLock { $0.append(config.title) }
      }
    }

    func handle(_ id: String) -> DesktopWindowHandle? {
      handles.withLock { $0.last { $0.windowID == id } }
    }

    func host(_ id: String) -> MockDesktopWindowHost? {
      handle(id)?.host as? MockDesktopWindowHost
    }
  }

  private func run(
    _ catalog: SceneCatalog,
    exercise: @escaping @Sendable (Windows, @Sendable () -> Void) async throws -> Void
  ) async throws -> DesktopWindowStats {
    let windows = Windows()
    defer { for driver in windows.drivers.withLock({ $0 }) { driver.close() } }
    return try await runOffCooperativePool {
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: true, maxDurationSeconds: 8,
          useMockLaunchContext: true),
        controller: windows.controller, windowFactory: { windows.makeHost($0) },
        accessKitDriverFactory: {
          let driver = AccessKitLiveDriver(candidatePaths: [])
          windows.drivers.withLock { $0.append(driver) }
          return driver
        })
      return try loop.run { [commands = loop.commands] in
        DesktopLaunchPlan(
          catalog: catalog,
          hooks: DesktopLoopHooks(onWindowBootstrap: { handle in
            windows.handles.withLock { $0.append(handle) }
          }),
          onWindowsReady: { _ in
            defer { windows.controller.requestStop() }
            try await exercise(windows) {
              commands.enqueue { $0.session?.daemon.applicationRequests.requestReopen() }
            }
          }, report: { $0 })
      }
    }
  }

  @Test("Bring-to-front and Dock reveal prewarmed surfaces", arguments: [false, true])
  func reveal(viaDock: Bool) async throws {
    let catalog = await AppSceneCatalog.resolve(
      scene: TupleScene(
        Window("Main", width: 180, height: 130) { Text("Workspace") }
          .initiallyVisible(false).keepAliveWhenAllWindowsClosed(),
        OverlayPanel("Hint", id: "hint", width: 120, height: 90) { Text("Hint") }
          .attachToParentWindow(id: "main")))
    let stats = try await run(catalog) { windows, reopen in
      let main = try #require(windows.host("main"))
      let child = try #require(windows.host("hint"))
      let primary = try #require(windows.handle("main"))
      let hint = try #require(windows.handle("hint"))
      let window = await primary.appHost.environment.windowController
      let env = await hint.appHost.environment
      let drivers = windows.drivers.withLock { $0 }
      try #require(drivers.count == 2)
      #expect(!drivers[0].dispatchRawAction(code: 0, targetID: 1))
      #expect(!drivers[1].dispatchRawAction(code: 0, targetID: 1))
      #expect(main.presentCount == 0 && child.presentCount == 0)
      #expect(!main.windowState.isVisible && !env.panelController.isVisible(id: "hint"))
      window.bringToFront(unhide: false, deminiaturize: false)
      await window.endEditing()
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          main.windowActions.withLock { $0.last == .endEditing }
        })
      #expect(!main.windowState.isVisible && main.presentCount == 0)
      if viaDock { reopen() } else { window.bringToFront() }
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          main.windowState.isVisible && main.presentCount > 0
        })
      #expect(child.presentCount == 0 && child.windowActions.withLock { $0.isEmpty })
      env.windowController.bringToFront()
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          child.windowState.isVisible && child.presentCount > 0
            && env.panelController.isVisible(id: "hint")
        })
      #expect(drivers[0].dispatchRawAction(code: 0, targetID: 1))
      #expect(drivers[1].dispatchRawAction(code: 0, targetID: 1))
      #expect(child.windowActions.withLock { $0 } == [.parent("Main")])
      env.panelController.toggle(id: "hint")
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          !child.windowState.isVisible && !env.panelController.isVisible(id: "hint")
        })
      #expect(child.windowActions.withLock { $0.last } == .parent(nil))
      #expect(!drivers[1].dispatchRawAction(code: 0, targetID: 1))
      if viaDock {
        windows.controller.requestClose(windowID: "main")
        try #require(
          await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            main.closeCount == 1 && child.closeCount == 1
          })
        reopen()
        try #require(
          await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            guard let next = windows.host("main") else { return false }
            return next !== main && next.windowState.isVisible && next.presentCount > 0
          })
      }
    }
    #expect(stats.windowsOpened == (viaDock ? 3 : 2))
  }

  @Test("Dock recreates a NamedScene with or without Settings", arguments: [true, false])
  func namedWindow(settings: Bool) async throws {
    let catalog = await { @AppActor in
      let workspace = NamedScene("Workspace") { Text("Primary") }
        .defaultSize(width: 250, height: 160).keepAliveWhenAllWindowsClosed()
      if settings {
        return AppSceneCatalog.resolve(scene: TupleScene(workspace, Settings { Text("Settings") }))
      }
      return AppSceneCatalog.resolve(scene: workspace)
    }()
    let stats = try await run(catalog) { windows, reopen in
      #expect(windows.handles.withLock { $0.map(\.windowID) } == ["Workspace"])
      let primary = try #require(windows.host("Workspace"))
      windows.controller.requestClose(windowID: "Workspace")
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) { primary.closeCount == 1 })
      reopen()
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          guard let window = windows.host("Workspace") else { return false }
          return window !== primary && window.presentCount > 0
        })
      let reopened = try #require(windows.host("Workspace"))
      #expect(reopened.windowState.isVisible && reopened.windowState.width == 250)
      if settings {
        let handle = try #require(windows.handle("Workspace"))
        await handle.appHost.environment.openWindow(id: "settings")
        try #require(
          await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            (windows.host("settings")?.presentCount ?? 0) > 0
          })
      }
    }
    #expect(stats.windowsOpened == (settings ? 3 : 2))
  }

  @Test("Settings Escape detaches and closes its child before closing the owner")
  func settingsChild() async throws {
    let catalog = await AppSceneCatalog.resolve(
      scene: TupleScene(
        Window("Main", width: 180, height: 130) { Text("Main") },
        Settings { Text("Settings") },
        OverlayPanel("Hint", id: "hint", width: 120, height: 90) { Text("Hint") }
          .attachToParentWindow(id: "settings").windowAutoOpen(false)))
    let stats = try await run(catalog) { windows, _ in
      let primary = try #require(windows.handle("main"))
      await primary.appHost.environment.openWindow(id: "settings")
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          (windows.host("settings")?.presentCount ?? 0) > 0
        })
      let settings = try #require(windows.handle("settings"))
      let panels = await settings.appHost.environment.panelController
      panels.show(id: "hint")
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          panels.isVisible(id: "hint") && (windows.host("hint")?.presentCount ?? 0) > 0
        })
      let child = try #require(windows.host("hint"))
      #expect(child.windowActions.withLock { $0.last } == .parent("Settings"))
      settings.host.enqueueSynthetic(.key(KeyEvent(code: .escape)))
      try #require(
        await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          child.closeCount == 1 && !settings.host.windowState.isOpen
        })
      #expect(windows.closeOrder.withLock { $0 } == ["Hint", "Settings"])
      #expect(child.windowActions.withLock { $0.last } == .parent(nil))
      #expect(!panels.isVisible(id: "hint") && primary.host.windowState.isOpen)
    }
    #expect(stats.windowsOpened == 3)
  }
}
