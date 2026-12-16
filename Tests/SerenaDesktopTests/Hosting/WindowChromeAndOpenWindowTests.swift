import Observation
import SerenaA11y
import SerenaCore
import SerenaDesktop
import SerenaGPU
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

// MARK: - Window chrome fixtures

private struct ComposePayload: Hashable, Sendable {
  let draftID: Int
  let subject: String
}

@AppActor
@Observable
private final class Phase33OpenWindowModel {
  var primaryClicks = 0
  var openedDrafts: [ComposePayload] = []
  var composeClicks = 0
  var settingsOpenedCount = 0
  var settingsClicks = 0
}

private struct Phase33PrimaryView: View {
  let model: Phase33OpenWindowModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Primary") {
        model.primaryClicks += 1
      }
      .frame(width: 240, height: 40)
      .id("primary-btn")

      Button("Open Compose") {
        openWindow(id: "compose", value: ComposePayload(draftID: 7, subject: "Quarterly Sync"))
      }
      .frame(width: 240, height: 40)
      .id("open-compose-btn")

      Button("Open Settings") {
        openWindow(id: "settings")
      }
      .frame(width: 240, height: 40)
      .id("open-settings-btn")
    }
    .padding(12)
  }
}

private struct Phase33ComposeView: View {
  let payload: ComposePayload
  let model: Phase33OpenWindowModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Draft #\(payload.draftID): \(payload.subject)")
        .id("compose-title")
      Button("Send") {
        model.composeClicks += 1
      }
      .frame(width: 220, height: 80)
      .id("compose-send-btn")
    }
    .padding(16)
    .onAppear {
      model.openedDrafts.append(payload)
    }
  }
}

private struct Phase33SettingsView: View {
  let model: Phase33OpenWindowModel

  var body: some View {
    Button("Settings Action") {
      model.settingsClicks += 1
    }
    .frame(width: 220, height: 80)
    .id("settings-btn")
    .onAppear {
      model.settingsOpenedCount += 1
    }
  }
}

private struct Phase33MultiWindowApp: App {
  let model: Phase33OpenWindowModel

  init() {
    self.model = Phase33OpenWindowModel()
  }

  init(model: Phase33OpenWindowModel) {
    self.model = model
  }

  var body: some Scene {
    Window("Inbox", id: "inbox", width: 400, height: 300) {
      Phase33PrimaryView(model: model)
    }
    .windowToolbarStyle(.unified)
    .windowMinSize(width: 320, height: 240)
    .windowMaxSize(width: 1400, height: 1000)

    WindowGroup("Compose", id: "compose", for: ComposePayload.self, width: 480, height: 360) {
      payload in
      Phase33ComposeView(payload: payload, model: model)
    }
    .windowStyle(.hiddenTitleBar)
    .windowMinSize(width: 360, height: 280)

    Window("Settings", id: "settings", width: 380, height: 260, autoOpen: false) {
      Phase33SettingsView(model: model)
    }
    .windowResizability(.contentSize)
  }
}

private struct Phase33DragRegionApp: App {
  var body: some Scene {
    Window("Chrome", id: "chrome", width: 500, height: 320) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 0) {
          Box()
            .frame(width: 300, height: 38)
            .windowDragRegion()
            .id("titlebar-drag")
        }
        Box()
          .frame(width: 200, height: 40)
          .windowDragRegion()
          .hidden()
          .id("hidden-drag")
      }
    }
    .windowToolbarStyle(.unified)
  }
}

private struct SafeAreaProbeView: View {
  @Environment(\.safeAreaInsets) private var safeArea

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("env:\(Int(safeArea.top)),\(Int(safeArea.leading))")
        .id("env-safe-label")
      GeometryReader { proxy in
        Text("geo:\(Int(proxy.safeAreaInsets.top)),\(Int(proxy.safeAreaInsets.leading))")
          .id("geo-safe-label")
      }
      .frame(width: 200, height: 24)
      VStack(alignment: .leading, spacing: 0) {
        Box()
          .frame(width: 60, height: 20)
          .id("padded-child")
      }
      .safeAreaPadding()
      .id("padded-container")
    }
  }
}

// MARK: - Tests

@Suite("Window Chrome, Safe Area, Drag Regions, Cursors, & OpenWindow")
struct WindowChromeAndOpenWindowTests {
  init() { SerenaGPUBackend.registerAsDefaultPipelineBackend() }

  @Test("Memory layout invariants hold: GPUInstance=128B, EnvironmentValues=8B, EnvDep<=32B")
  func memoryLayoutInvariants() {
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("Scene chrome modifiers propagate cleanly into WindowSceneDescriptor and WindowConfig")
  @AppActor
  func sceneChromeModifiersPropagate() {
    let catalog = AppSceneCatalog.resolve(Phase33MultiWindowApp())
    #expect(catalog.windows.count == 3)

    let inbox = catalog.windows[0]
    #expect(inbox.id == "inbox")
    #expect(inbox.titlebarStyle == .unified)
    #expect(inbox.minSize == SIMD2<Float>(320, 240))
    #expect(inbox.maxSize == SIMD2<Float>(1400, 1000))
    #expect(inbox.resizable)
    #expect(inbox.autoOpenOnLaunch)
    let inboxConfig = inbox.makeWindowConfig(visible: false)
    #expect(inboxConfig.titlebarStyle == .unified)
    #expect(inboxConfig.minSize == SIMD2<Float>(320, 240))
    #expect(inboxConfig.maxSize == SIMD2<Float>(1400, 1000))
    #expect(inboxConfig.resizable)

    let compose = catalog.windows[1]
    #expect(compose.id == "compose")
    #expect(compose.isGroup)
    #expect(compose.titlebarStyle == .hiddenTitleBar)
    #expect(compose.minSize == SIMD2<Float>(360, 280))
    #expect(!compose.autoOpenOnLaunch)
    #expect(compose.valueTypeID == ObjectIdentifier(ComposePayload.self))
    let composeConfig = compose.makeWindowConfig(visible: false)
    #expect(composeConfig.titlebarStyle == .hiddenTitleBar)
    #expect(composeConfig.minSize == SIMD2<Float>(360, 280))

    let settings = catalog.windows[2]
    #expect(settings.id == "settings")
    #expect(!settings.isGroup)
    #expect(!settings.resizable)
    #expect(settings.resizability == .contentSize)
    #expect(!settings.autoOpenOnLaunch)
    #expect(!settings.makeWindowConfig(visible: false).resizable)
  }

  @Test("safeAreaChange updates EnvironmentValues, GeometryProxy, and safeAreaPadding live")
  @AppActor
  func safeAreaChangePropagatesLive() async throws {
    let host = await SerenaAppHost.start(
      root: SafeAreaProbeView(),
      width: 400,
      height: 300,
      safeAreaInsets: EdgeInsets(top: 28, leading: 76, bottom: 0, trailing: 0)
    )
    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "env-safe-label")?.label == "env:28,76")
    #expect(host.semanticTree.node(forKey: "geo-safe-label")?.label == "geo:28,76")
    let initialContainer = try #require(host.layoutRect(forKey: "padded-container"))
    let initialChild = try #require(host.layoutRect(forKey: "padded-child"))
    #expect(abs((initialChild.x - initialContainer.x) - 76.0) < 0.5)
    #expect(abs((initialChild.y - initialContainer.y) - 28.0) < 0.5)

    try await host.dispatch(
      .safeAreaChange(EdgeInsets(top: 52, leading: 84, bottom: 16, trailing: 0)),
      at: 0.1
    )
    #expect(host.needsCommit)
    _ = await host.commit(at: 0.1)
    #expect(host.semanticTree.node(forKey: "env-safe-label")?.label == "env:52,84")
    #expect(host.semanticTree.node(forKey: "geo-safe-label")?.label == "geo:52,84")
    let updatedContainer = try #require(host.layoutRect(forKey: "padded-container"))
    let updatedChild = try #require(host.layoutRect(forKey: "padded-child"))
    #expect(abs((updatedChild.x - updatedContainer.x) - 84.0) < 0.5)
    #expect(abs((updatedChild.y - updatedContainer.y) - 52.0) < 0.5)
    #expect(
      host.environment.safeAreaInsets == EdgeInsets(top: 52, leading: 84, bottom: 16, trailing: 0)
    )
  }

  @Test("windowDragRegion collects visible rects, skips hidden/unmounted, and forwards to host")
  func windowDragRegionCollectionAndForwarding() async throws {
    let controller = DesktopAppController()
    let createdHosts = Mutex<[MockDesktopWindowHost]>([])

    let stats = try await runOffCooperativePool(name: "test.p33.drag") {
      try DesktopAppLauncher.run(
        makeApp: { Phase33DragRegionApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxDurationSeconds: 10.0, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let mock = MockDesktopWindowHost(config: config)
          createdHosts.withLock { $0.append(mock) }
          return mock
        },
        onWindowsReady: { handles in
          let handle = handles[0]
          let ok = await waitUntilDesktopCondition {
            let rects = createdHosts.withLock { $0.first?.latestDragRegions ?? [] }
            return rects.count == 1
              && abs(rects[0].width - 300) < 1.0 && abs(rects[0].height - 38) < 1.0
          }
          #expect(ok)
          let appRegions = await handle.appHost.windowDragRegions()
          #expect(appRegions.count == 1)
          #expect(abs(appRegions[0].width - 300) < 1.0 && abs(appRegions[0].height - 38) < 1.0)
          controller.requestStop()
        }
      )
    }
    #expect(stats.windowsOpened == 1)
    let forwarded = createdHosts.withLock { $0.first?.latestDragRegions ?? [] }
    #expect(forwarded.count == 1)

    // Verify unmounting a `.windowDragRegion()` clears `windowDragRegions()` cleanly.
    let toggleHost = await SerenaAppHost.start(
      root: AnyView(Box().frame(width: 220, height: 32).windowDragRegion()),
      width: 300,
      height: 200
    )
    _ = await toggleHost.commit(at: 0.0)
    #expect(await toggleHost.windowDragRegions().count == 1)
    await { @AppActor in
      toggleHost.root = AnyView(Box().frame(width: 220, height: 32))
      _ = await toggleHost.commit(at: 0.1)
      #expect(toggleHost.windowDragRegions().isEmpty)
    }()
  }

  @Test("cursor and pointerStyle override activeCursorStyle front-to-back across nested views")
  @AppActor
  func cursorModifierFrontToBack() async throws {
    let view = VStack(alignment: .leading, spacing: 0) {
      Box()
        .frame(width: 80, height: 80)
        .background(Color.blue)
        .pointerStyle(.grab)
        .id("inner-grab")
      Box()
        .frame(width: 80, height: 80)
        .background(Color.green)
        .id("inner-inherit")
      Button("Custom") {}
        .frame(width: 80, height: 40)
        .cursor(.colResize)
        .id("btn-custom")
    }
    .frame(width: 200, height: 240)
    .background(Color.black)
    .cursor(.ewResize)
    .id("outer-ew")

    let host = await SerenaAppHost.start(root: view, width: 240, height: 260)
    _ = try await host.commitAndRender(at: 0.0)

    let grabRect = try #require(host.layoutRect(forKey: "inner-grab"))
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2(grabRect.x + 20, grabRect.y + 20), phase: .moved)),
      at: 0.1
    )
    #expect(host.activeCursorStyle == .grab)

    let inheritRect = try #require(host.layoutRect(forKey: "inner-inherit"))
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(inheritRect.x + 20, inheritRect.y + 20), phase: .moved)
      ),
      at: 0.2
    )
    #expect(host.activeCursorStyle == .ewResize)

    let btnRect = try #require(host.layoutRect(forKey: "btn-custom"))
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2(btnRect.x + 20, btnRect.y + 15), phase: .moved)),
      at: 0.3
    )
    #expect(host.activeCursorStyle == .colResize)
  }

  @Test("openWindow spawns typed WindowGroup and focuses single-instance Window independently")
  func openWindowDynamicMultiWindowLifecycle() async throws {
    let controller = DesktopAppController()
    let sharedWake = SharedMockQueueWake()
    let createdHosts = Mutex<[MockDesktopWindowHost]>([])
    let modelBox = Mutex<Phase33OpenWindowModel?>(nil)

    let stats = try await runOffCooperativePool(name: "test.p33.openwindow") {
      try DesktopAppLauncher.run(
        makeApp: {
          let model = Phase33OpenWindowModel()
          modelBox.withLock { $0 = model }
          return Phase33MultiWindowApp(model: model)
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxDurationSeconds: 15.0, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in
          let mock = MockDesktopWindowHost(config: config, sharedWake: sharedWake)
          createdHosts.withLock { $0.append(mock) }
          return mock
        },
        onWindowsReady: { handles in
          #expect(handles.count == 1)
          let inbox = handles[0]
          let model = try #require(modelBox.withLock { $0 })
          let snapshotHosts: @Sendable () -> [MockDesktopWindowHost] = {
            createdHosts.withLock { $0 }
          }
          try await Self.verifyComposeWindowLifecycle(
            inbox: inbox, model: model, snapshotHosts: snapshotHosts
          )
          try await Self.verifySettingsSingleInstanceRaise(
            inbox: inbox, model: model, snapshotHosts: snapshotHosts
          )
          #expect(await clickDesktopButton(key: "primary-btn", handle: inbox))
          #expect(await waitUntilDesktopCondition { await model.primaryClicks == 1 })
          controller.requestStop()
        }
      )
    }

    #expect(stats.windowsOpened == 3)
    let allHosts = createdHosts.withLock { $0 }
    #expect(allHosts.count == 3)
    for host in allHosts {
      #expect(host.closeCount == 1)
    }
  }

  private static func verifyComposeWindowLifecycle(
    inbox: DesktopWindowHandle,
    model: Phase33OpenWindowModel,
    snapshotHosts: @escaping @Sendable () -> [MockDesktopWindowHost]
  ) async throws {
    #expect(await clickDesktopButton(key: "open-compose-btn", handle: inbox))
    let composeOpened = await waitUntilDesktopCondition {
      let hosts = snapshotHosts()
      let host = hosts.count >= 2 ? hosts[1] : nil
      let draftCount = await model.openedDrafts.count
      return (host?.presentCount ?? 0) >= 1 && draftCount == 1
    }
    #expect(composeOpened)

    let hostsAfterCompose = snapshotHosts()
    let composeHost = try #require(hostsAfterCompose.count >= 2 ? hostsAfterCompose[1] : nil)
    #expect(composeHost.initialConfig.titlebarStyle == .hiddenTitleBar)
    #expect(composeHost.initialConfig.minSize == SIMD2<Float>(360, 280))
    #expect(composeHost.presentCount >= 1)
    #expect(await model.openedDrafts == [ComposePayload(draftID: 7, subject: "Quarterly Sync")])

    let sendPoint = SIMD2<Float>(100, 75)
    composeHost.enqueueSynthetic(
      .pointer(PointerEvent(position: sendPoint, button: .primary, phase: .down))
    )
    composeHost.enqueueSynthetic(
      .pointer(PointerEvent(position: sendPoint, button: .primary, phase: .up))
    )
    #expect(await waitUntilDesktopCondition { await model.composeClicks == 1 })

    composeHost.enqueueSynthetic(.closeRequested)
    let composeClosed = await waitUntilDesktopCondition {
      composeHost.closeCount == 1 && !composeHost.windowState.isOpen
    }
    #expect(composeClosed)
    #expect(inbox.host.windowState.isOpen)
  }

  private static func verifySettingsSingleInstanceRaise(
    inbox: DesktopWindowHandle,
    model: Phase33OpenWindowModel,
    snapshotHosts: @escaping @Sendable () -> [MockDesktopWindowHost]
  ) async throws {
    #expect(await clickDesktopButton(key: "open-settings-btn", handle: inbox))
    let settingsOpened = await waitUntilDesktopCondition {
      let count = snapshotHosts().count
      let opened = await model.settingsOpenedCount
      return count == 3 && opened == 1
    }
    #expect(settingsOpened)
    let hostsAfterSettings = snapshotHosts()
    let settingsHost = try #require(hostsAfterSettings.count >= 3 ? hostsAfterSettings[2] : nil)
    #expect(!settingsHost.initialConfig.resizable)

    #expect(await clickDesktopButton(key: "open-settings-btn", handle: inbox))
    #expect(await waitUntilDesktopCondition { settingsHost.raiseCount >= 1 })
    #expect(snapshotHosts().count == 3)
  }

  @Test("liveResizeChange toggles presentsWithTransaction on RenderPipeline cleanly")
  func liveResizeTogglesPresentsWithTransaction() async throws {
    let pipeline = await RenderPipeline(width: 320, height: 240, preferNativeWebGPU: false)
    #expect(!(await pipeline.presentsWithTransaction))
    await pipeline.setPresentsWithTransaction(true)
    #expect(await pipeline.presentsWithTransaction)
    await pipeline.setPresentsWithTransaction(false)
    #expect(!(await pipeline.presentsWithTransaction))

    let controller = DesktopAppController()
    let stats = try await runOffCooperativePool(name: "test.p33.liveresize") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxDurationSeconds: 10.0, useMockLaunchContext: true
        ),
        controller: controller,
        windowFactory: { config in MockDesktopWindowHost(config: config) },
        onWindowsReady: { handles in
          let handle = handles[0]
          #expect(!(await handle.appHost.pipeline.presentsWithTransaction))

          handle.host.enqueueSynthetic(.liveResizeChange(true))
          let enabled = await waitUntilDesktopCondition {
            await handle.appHost.pipeline.presentsWithTransaction
          }
          #expect(enabled)

          handle.host.enqueueSynthetic(.liveResizeChange(false))
          let disabled = await waitUntilDesktopCondition {
            !(await handle.appHost.pipeline.presentsWithTransaction)
          }
          #expect(disabled)
          controller.requestStop()
        }
      )
    }
    #expect(stats.windowsOpened == 1)
  }
}
