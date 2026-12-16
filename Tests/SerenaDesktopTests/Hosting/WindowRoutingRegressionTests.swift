import Observation
import SerenaA11y
import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

// MARK: - Edge-Case Fixtures

private struct TypeKeyedDoc: Hashable, Sendable {
  let slug: String
}

private struct UnmatchedPayload: Hashable, Sendable {
  let code: Int
}

@AppActor
@Observable
private final class EdgeOpenWindowModel {
  var utilityAppearCount = 0
  var typeKeyedSlugs: [String] = []
}

private struct EdgePrimaryView: View {
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button("Open Utility") { openWindow(id: "utility") }
        .frame(width: 200, height: 32)
        .id("open-utility")
      Button("Open TypeKeyed") { openWindow(value: TypeKeyedDoc(slug: "roadmap")) }
        .frame(width: 200, height: 32)
        .id("open-typekeyed")
      Button("Open Unknown") {
        openWindow(id: "does-not-exist")
        openWindow(id: "utility", value: UnmatchedPayload(code: 99))
        openWindow(value: UnmatchedPayload(code: 99))
      }
      .frame(width: 200, height: 32)
      .id("open-unknown")
    }
    .padding(8)
  }
}

private struct EdgeOpenWindowApp: App {
  let model: EdgeOpenWindowModel

  init() {
    self.model = EdgeOpenWindowModel()
  }

  init(model: EdgeOpenWindowModel) {
    self.model = model
  }

  var body: some Scene {
    Window("Main", id: "main", width: 320, height: 220) {
      EdgePrimaryView()
    }
    Window("Utility", id: "utility", width: 260, height: 180, autoOpen: false) {
      Text("Utility")
        .onAppear { model.utilityAppearCount += 1 }
    }
    WindowGroup("Doc", for: TypeKeyedDoc.self, width: 260, height: 180) { doc in
      Text(doc.slug)
        .onAppear { model.typeKeyedSlugs.append(doc.slug) }
    }
  }
}

private struct ParameterizedOnlyApp: App {
  var body: some Scene {
    WindowGroup("OnlyParam", id: "only-param", for: TypeKeyedDoc.self) { doc in
      Text(doc.slug)
    }
  }
}

@AppActor
@Observable
private final class DragTitlebarModel {
  var query = "hello"
  var showModal = false
}

private struct DragTitlebarWithControlsView: View {
  let model: DragTitlebarModel

  var body: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .center, spacing: 12) {
          Button("Back") {}
            .frame(width: 60, height: 28)
            .id("tb-back-btn")
          TextField(
            "Search",
            text: Binding(get: { model.query }, set: { model.query = $0 })
          )
          .frame(width: 140, height: 28)
          .id("tb-search-field")
          Spacer()
        }
        .frame(width: 480, height: 44)
        .windowDragRegion()
        .id("tb-drag-bar")
      }
      if model.showModal {
        Box()
          .frame(width: 200, height: 120)
          .background(Color.black)
          .modal(true)
          .id("active-modal")
      }
    }
    .frame(width: 480, height: 300)
  }
}

private struct ObservedSafeAreaView: View {
  @Environment(\.safeAreaInsets) private var insets

  var body: some View {
    ObservedSubtree(id: "safe-subtree") {
      SafeAreaLeafView()
    }
  }
}

private struct SafeAreaLeafView: View {
  @Environment(\.safeAreaInsets) private var insets

  var body: some View {
    Text("top:\(Int(insets.top))").id("safe-leaf")
  }
}

// MARK: - Regression Tests

@Suite("Window routing, drag regions and safe areas")
struct WindowRoutingRegressionTests {
  init() { SerenaGPUBackend.registerAsDefaultPipelineBackend() }

  @Test("windowDragRegions subtracts interactive Button & TextField controls and respects modal")
  @AppActor
  func dragRegionsSubtractControlsAndRespectModal() async throws {
    let model = DragTitlebarModel()
    let host = await SerenaAppHost.start(
      root: DragTitlebarWithControlsView(model: model),
      width: 480,
      height: 300
    )
    _ = await host.commit(at: 0.0)

    let regions = host.windowDragRegions()
    #expect(!regions.isEmpty)
    let store = SDL3DragRegionStore(regions)

    let btnRect = try #require(host.layoutRect(forKey: "tb-back-btn"))
    let fieldRect = try #require(host.layoutRect(forKey: "tb-search-field"))
    #expect(!store.isDraggable(x: btnRect.x + btnRect.width * 0.5, y: btnRect.y + 14))
    #expect(!store.isDraggable(x: fieldRect.x + fieldRect.width * 0.5, y: fieldRect.y + 14))
    // Open spacer area on the right of the unified titlebar remains draggable.
    #expect(store.isDraggable(x: 420, y: 22))

    // Presenting an active modal suppresses drag regions outside the modal scope.
    model.showModal = true
    _ = await host.commit(at: 0.1)
    #expect(host.windowDragRegions().isEmpty)

    model.showModal = false
    _ = await host.commit(at: 0.2)
    #expect(!host.windowDragRegions().isEmpty)
  }

  private func makeWorkerContext() async -> DesktopWindowContext {
    let descriptor = WindowSceneDescriptor(
      id: "retry", title: "Retry", width: 320, height: 200, isGroup: false,
      makeRoot: { AnyView(Box()) }
    )
    let host = MockDesktopWindowHost(config: descriptor.makeWindowConfig(visible: false))
    let appChannel = DesktopAppWorkChannel()
    let renderChannel = DesktopRenderSignalChannel()
    let controller = DesktopAppController()
    let statsStore = DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "mock")
    let shellControls = DesktopShellControlStore(
      initialWindowState: host.windowState, wakeHandle: host.wakeHandle
    )
    let (appState, _) = await DesktopWindowLoop.startWindowAppState(
      descriptor: descriptor,
      width: 320,
      height: 200,
      safeAreaInsets: .zero,
      scale: 1.0,
      preferNativeWebGPU: false,
      clipboard: host.clipboard,
      openWindowAction: .default,
      appChannel: appChannel,
      renderChannel: renderChannel
    )
    return DesktopWindowContext(
      windowID: "retry",
      descriptor: descriptor,
      host: host,
      appState: appState,
      shellControls: shellControls,
      appChannel: appChannel,
      renderChannel: renderChannel,
      a11yBridge: nil,
      controller: controller,
      statsStore: statsStore,
      options: DesktopLaunchOptions(preferNativeWebGPU: false, visible: false),
      elapsedSeconds: { 0.0 }
    )
  }

  @Test(
    "A failed presentation cancels the idle app worker and stops the desktop session",
    .timeLimit(.minutes(1))
  )
  @AppActor
  func failedPresentationStopsIdleWorker() async throws {
    struct PresentationFailure: Error {}
    enum Event { case presented, failed, stopped }

    let context = await makeWorkerContext()
    let (events, signal) = AsyncStream<Event>.makeStream()
    var iterator = events.makeAsyncIterator()
    context.controller.attach(wakeHandle: context.host.wakeHandle) { signal.yield(.stopped) }
    let failPresentation = Atomic(false)
    let errors = DesktopErrorBox()
    let workers = DesktopWindowWorkers(context: context) {
      if failPresentation.load(ordering: .acquiring) {
        signal.yield(.failed)
        throw PresentationFailure()
      }
      signal.yield(.presented)
      return DesktopPresentRecordOutcome(
        hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0
      )
    }
    let task = workers.start(reportingTo: errors)
    defer {
      task.cancel()
      context.controller.detach()
      signal.finish()
    }

    // Only the app worker can request the first frame. Resuming on AppActor after that
    // request lets it finish its batch and suspend on the empty work channel.
    try #require(await iterator.next() == .presented)
    let readiness = context.appState.queryReadiness()
    try #require(!readiness.needsCommit && !readiness.needsPresent)
    try #require(!context.appChannel.hasPendingWork)
    failPresentation.store(true, ordering: .releasing)
    context.renderChannel.requestPresent()

    try #require(await iterator.next() == .failed)
    // The session reports stop only after the task group has joined both workers.
    try #require(await iterator.next() == .stopped)
    await task.value
    #expect(errors.take() is PresentationFailure)
    #expect(context.controller.isStopRequested)
  }

  @Test("drainRenderPresentationBurst retries reconfigure when idle with zero active animations")
  func renderBurstRetriesReconfigureWhenIdle() async throws {
    let context = await makeWorkerContext()
    let attempts = Mutex(0)
    let workers = DesktopWindowWorkers(
      context: context,
      presentOverride: {
        let count = attempts.withLock { current -> Int in
          current += 1
          return current
        }
        return DesktopPresentRecordOutcome(
          hitMaxFrames: false,
          shouldRetryReconfigure: count == 1,
          retryCount: count == 1 ? 1 : 0
        )
      }
    )
    try await workers.drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(presentRequested: true)
    )
    #expect(attempts.withLock { $0 } == 2)
  }

  @Test("openWindow reopens closed single-instance Window, handles type-keyed, and ignores unknown")
  func openWindowReopenTypeKeyedAndUnknown() async throws {
    let controller = DesktopAppController()
    let sharedWake = SharedMockQueueWake()
    let createdHosts = Mutex<[MockDesktopWindowHost]>([])
    let modelBox = Mutex<EdgeOpenWindowModel?>(nil)

    let stats = try await runOffCooperativePool(name: "test.p33.openwindow-edge") {
      try DesktopAppLauncher.run(
        makeApp: {
          let model = EdgeOpenWindowModel()
          modelBox.withLock { $0 = model }
          return EdgeOpenWindowApp(model: model)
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
          let main = handles[0]
          let model = try #require(modelBox.withLock { $0 })

          // Unknown ID and mismatched payload types are clean no-ops.
          #expect(await clickDesktopButton(key: "open-unknown", handle: main))
          try? await Task.sleep(for: .milliseconds(30))
          #expect(createdHosts.withLock { $0.count } == 1)

          // Open single-instance Window("utility"), close it, then reopen it cleanly.
          #expect(await clickDesktopButton(key: "open-utility", handle: main))
          #expect(await waitUntilDesktopCondition { await model.utilityAppearCount == 1 })
          let firstUtility = try #require(createdHosts.withLock { $0.count >= 2 ? $0[1] : nil })
          firstUtility.enqueueSynthetic(.closeRequested)
          #expect(await waitUntilDesktopCondition { firstUtility.closeCount == 1 })

          #expect(await clickDesktopButton(key: "open-utility", handle: main))
          #expect(await waitUntilDesktopCondition { await model.utilityAppearCount == 2 })
          #expect(createdHosts.withLock { $0.count } == 3)

          // Open type-keyed WindowGroup(for: TypeKeyedDoc.self) via openWindow(value:).
          #expect(await clickDesktopButton(key: "open-typekeyed", handle: main))
          #expect(await waitUntilDesktopCondition { await model.typeKeyedSlugs == ["roadmap"] })
          #expect(createdHosts.withLock { $0.count } == 4)
          controller.requestStop()
        }
      )
    }
    #expect(stats.windowsOpened == 4)
  }

  @Test("App with only parameterized WindowGroup throws DesktopAppError.noScenesDeclared")
  func parameterizedOnlyAppThrowsNoScenesDeclared() async {
    let result = await Task {
      do {
        _ = try await runOffCooperativePool(name: "test.p33.param-only") {
          try DesktopAppLauncher.run(
            makeApp: { ParameterizedOnlyApp() },
            options: DesktopLaunchOptions(
              preferNativeWebGPU: false, visible: false, enableAccessibility: false,
              useMockLaunchContext: true
            ),
            windowFactory: { config in MockDesktopWindowHost(config: config) }
          )
        }
        return false
      } catch let error as DesktopAppError {
        return error == .noScenesDeclared
      } catch {
        return false
      }
    }.value
    #expect(result)
  }

  @Test("ObservedSubtree invalidates on safeAreaChange and skips identical safeAreaChange")
  @AppActor
  func observedSubtreeSafeAreaInvalidation() async throws {
    let host = await SerenaAppHost.start(
      root: ObservedSafeAreaView(),
      width: 300,
      height: 200,
      safeAreaInsets: EdgeInsets(top: 28, leading: 0, bottom: 0, trailing: 0)
    )
    _ = await host.commit(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "safe-subtree") == 1)
    #expect(host.semanticTree.node(forKey: "safe-leaf")?.label == "top:28")

    // Identical safeAreaChange does not dirty or re-evaluate.
    try await host.dispatch(
      .safeAreaChange(EdgeInsets(top: 28, leading: 0, bottom: 0, trailing: 0)), at: 0.1
    )
    #expect(!host.needsCommit)
    #expect(host.evaluationCount(forSubtree: "safe-subtree") == 1)

    // Changed safeAreaChange invalidates and re-evaluates the ObservedSubtree.
    try await host.dispatch(
      .safeAreaChange(EdgeInsets(top: 52, leading: 0, bottom: 0, trailing: 0)), at: 0.2
    )
    #expect(host.needsCommit)
    _ = await host.commit(at: 0.2)
    #expect(host.evaluationCount(forSubtree: "safe-subtree") == 2)
    #expect(host.semanticTree.node(forKey: "safe-leaf")?.label == "top:52")
  }

  @Test("cursor resets to .default on pointer exit and disabled views suppress cursor overrides")
  @AppActor
  func cursorHoverExitAndDisabledSuppression() async throws {
    let view = VStack(alignment: .leading, spacing: 0) {
      Box()
        .frame(width: 100, height: 50)
        .background(Color.blue)
        .cursor(.grab)
        .id("enabled-grab")
      Box()
        .frame(width: 100, height: 50)
        .background(Color.red)
        .cursor(.grabbing)
        .disabled(true)
        .id("disabled-grab")
    }
    .frame(width: 160, height: 140)
    .background(Color.black)
    .cursor(.ewResize)

    let host = await SerenaAppHost.start(root: view, width: 200, height: 180)
    _ = try await host.commitAndRender(at: 0.0)

    let enabledRect = try #require(host.layoutRect(forKey: "enabled-grab"))
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(enabledRect.x + 20, enabledRect.y + 20), phase: .moved)
      ),
      at: 0.1
    )
    #expect(host.activeCursorStyle == .grab)

    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(enabledRect.x + 20, enabledRect.y + 20), phase: .exited)
      ),
      at: 0.2
    )
    #expect(host.activeCursorStyle == .default)

    let disabledRect = try #require(host.layoutRect(forKey: "disabled-grab"))
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(disabledRect.x + 20, disabledRect.y + 20), phase: .moved)
      ),
      at: 0.3
    )
    #expect(host.activeCursorStyle == .default)
  }
}
