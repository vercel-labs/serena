import Observation
import SerenaA11y
import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import SerenaWebView
import Synchronization
import Testing

@testable import SerenaTesting

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
private final class Phase49HeadlessDemoModel {
  var showSheet: Bool = false
}

private struct Phase49HeadlessSplitDocsView: View {
  let model: Phase49HeadlessDemoModel

  var body: some View {
    NavigationSplitView(sidebarWidth: 160, showsHeaderBar: false) {
      VStack(spacing: 8) {
        Text("Navigation").id("nav-heading")
        Button("Toggle Sheet") {
          model.showSheet.toggle()
        }
        .id("toggle-sheet-btn")
      }
      .padding(12)
    } detail: {
      ScrollView(.vertical) {
        VStack(spacing: 0) {
          Rectangle()
            .fill(Color(red: 0.12, green: 0.16, blue: 0.24, alpha: 1.0))
            .frame(height: 60)
          WebView(
            html: "<title>Docs</title><main><h1>Serena Documentation</h1></main>",
            baseURL: URL(string: "https://serena.dev/docs")
          )
          .frame(height: 220)
          .id("docs-webview")
          Rectangle()
            .fill(Color(red: 0.18, green: 0.22, blue: 0.30, alpha: 1.0))
            .frame(height: 520)
        }
        .frame(maxWidth: .infinity)
      }
      .frame(height: 320)
      .id("docs-scroll")
    }
    .sheet(
      isPresented: Binding(
        get: { model.showSheet },
        set: { model.showSheet = $0 }
      )
    ) {
      VStack(spacing: 8) {
        Text("Sheet Overlay").id("sheet-heading")
        Button("Close Sheet") {
          model.showSheet = false
        }
        .id("close-sheet-btn")
      }
      .frame(width: 240, height: 140)
      .id("sheet-card")
    }
  }
}

@Suite("HeadlessSession WebView Semantics, Scroll Clipping & PixelDiff Proof")
struct HeadlessWebViewTests {
  @Test(
    "HeadlessSession auto-selects isolated headless WebView, .webArea semantics, scroll & sheet"
  )
  @AppActor
  func headlessSessionWebViewEndToEnd() async throws {
    let model = Phase49HeadlessDemoModel()
    let session = try await HeadlessSession(
      width: 560,
      height: 320,
      theme: .light,
      reducedMotion: true
    ) {
      Phase49HeadlessSplitDocsView(model: model)
    }

    #expect(session.host.environment.webViewDriver.backendName == "headless")

    let webNode = try #require(session.host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(webNode.label == "Docs")
    #expect(webNode.value == "https://serena.dev/docs")
    let json = try await session.treeJSON()
    #expect(json.contains("\"role\":\"web-area\""))
    #expect(json.contains("Docs"))

    let initial = try #require(session.nativeSurfacePlacements.first)
    #expect(!initial.isHidden)
    #expect(!initial.isOccludedByOverlay)
    #expect(initial.isEffectivelyVisible)
    #expect(initial.rect.x >= 150)
    #expect(initial.rect.height == 220)

    let fbInitial = try await session.framebuffer()

    let pressedOpen = try await session.press(id: "toggle-sheet-btn")
    #expect(pressedOpen)
    let occluded = try #require(session.nativeSurfacePlacements.first)
    #expect(occluded.isOccludedByOverlay)
    #expect(!occluded.isEffectivelyVisible)

    let fbWithSheet = try await session.framebuffer()
    let openDiff = PixelDiff.compare(fbInitial, fbWithSheet)
    #expect(openDiff.mismatchedPixels > 5_000)

    let pressedClose = try await session.press(id: "close-sheet-btn")
    #expect(pressedClose)
    let afterDismiss = try #require(session.nativeSurfacePlacements.first)
    #expect(!afterDismiss.isOccludedByOverlay)
    #expect(afterDismiss.isEffectivelyVisible)

    let fbAfterDismiss = try await session.framebuffer()
    let restoreDiff = PixelDiff.compare(fbInitial, fbAfterDismiss)
    #expect(restoreDiff.mismatchedPixels == 0)

    await session.host.setScrollOffset(forKey: "docs-scroll", offset: SIMD2(0, 360))
    let scrolledOut = try #require(session.nativeSurfacePlacements.first)
    #expect(scrolledOut.isHidden)
    #expect(!scrolledOut.isEffectivelyVisible)
    #expect(scrolledOut.clipRect.height == 0)

    await session.host.setScrollOffset(forKey: "docs-scroll", offset: SIMD2(0, 0))
    let scrolledBack = try #require(session.nativeSurfacePlacements.first)
    #expect(!scrolledBack.isHidden)
    #expect(scrolledBack.isEffectivelyVisible)
    #expect(scrolledBack.clipRect.height == 220)
  }

  @Test("HeadlessSession accepts custom WebViewDriver via applyEnvironment")
  @AppActor
  func headlessSessionCustomWebViewDriver() async throws {
    let customDriver = HeadlessWebViewDriver()
    let session = try await HeadlessSession(
      width: 320,
      height: 200,
      applyEnvironment: { $0.webViewDriver = customDriver },
      root: {
        WebView(html: "<title>Custom</title><p>Injected</p>")
      }
    )

    #expect(session.host.environment.webViewDriver === customDriver)
    #expect(customDriver.activeSurfaceCount == 1)
    let handle = try #require(customDriver.activeHandles().first)
    #expect(customDriver.navigationState(for: handle).title == "Custom")
    #expect(session.nativeSurfacePlacements.count == 1)
  }

  #if !os(WASI)
    @Test("DesktopAppLauncher forwards nativeWindowHandle & dismantles native surfaces cleanly")
    func liveWindowSessionForwardsParentWindowAndDismantleOrder() async throws {
      let expectedHandle = NativeSurfaceHandle(
        bitPattern: UInt(truncatingIfNeeded: 0xCAFE_BABE_5678 as UInt64)
      )
      let webDriver = RecordingParentWebViewDriver()
      let customDriver = RecordingParentSurfaceDriver()
      let customParent = Mutex<NativeSurfaceHandle?>(nil)
      let dismantleCalled = Mutex<Bool>(false)

      let runner = DedicatedWebViewWindowThread(name: "test.p49.webview.live")
      defer { runner.executor.stop() }
      let stats = try await runner.runSync {
        try DesktopAppLauncher.runSingleWindow(
          width: 320,
          height: 220,
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false,
            visible: false,
            enableAccessibility: false,
            maxFrames: 1,
            useMockLaunchContext: true
          ),
          windowFactory: { config in
            Phase49MockLiveWindowHost(config: config, nativeWindowHandle: expectedHandle)
          },
          makeRoot: {
            VStack {
              WebView(html: "<title>LiveDesktop</title>")
                .webViewDriver(webDriver)
                .frame(width: 200, height: 100)
              Phase49LiveRepresentable(
                driver: customDriver,
                onMake: { h in customParent.withLock { $0 = h } },
                onDismantle: { dismantleCalled.withLock { $0 = true } }
              )
              .frame(width: 200, height: 100)
            }
          }
        )
      }

      #expect(stats.framesPresented == 1)
      #expect(webDriver.capturedParents == [expectedHandle])
      #expect(customParent.withLock { $0 } == expectedHandle)
      #expect(dismantleCalled.withLock { $0 })
      #expect(webDriver.inner.activeSurfaceCount == 0)
      #expect(customDriver.activeCount == 0)
    }
  #endif
}

#if !os(WASI)
  private actor DedicatedWebViewWindowThread {
    nonisolated let executor: DedicatedThreadExecutor

    init(name: String) {
      self.executor = DedicatedThreadExecutor(name: name)
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor {
      unsafe executor.asUnownedSerialExecutor()
    }

    func runSync<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
      try work()
    }
  }
#endif

private struct Phase49ToolingNoopWake: WindowWakeHandle { func wake() {} }

private final class Phase49MockLiveWindowHost: LiveWindowHost, @unchecked Sendable {
  private let state: Mutex<WindowState>
  let clipboard: any ClipboardStore = MemoryClipboard()
  let videoDriverName = "mock"
  let wakeHandle: any WindowWakeHandle = Phase49ToolingNoopWake()
  let nativeWindowHandle: NativeSurfaceHandle?

  init(config: WindowConfig, nativeWindowHandle: NativeSurfaceHandle?) {
    self.state = Mutex(WindowState(config: config))
    self.nativeWindowHandle = nativeWindowHandle
  }

  var windowState: WindowState { state.withLock { $0 } }
  func pollEvents() -> [HostEvent] { [] }
  func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] { [] }
  func enqueueSynthetic(_: HostEvent) {}
  func present(framebuffer _: HostFramebuffer) {}
  func requestRedraw() { state.withLock { $0.needsRedraw = true } }
  func close() { state.withLock { $0.isOpen = false } }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver("mock")
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
}

private final class RecordingParentWebViewDriver: WebViewDriver {
  let inner = HeadlessWebViewDriver()
  private let parents = Mutex<[NativeSurfaceHandle?]>([])
  var backendName: String { "recording-headless" }
  var isAvailable: Bool { true }
  var capturedParents: [NativeSurfaceHandle?] { parents.withLock { $0 } }

  func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    parents.withLock { $0.append(parentWindow) }
    return try inner.createWebView(
      parentWindow: parentWindow, configuration: configuration, wake: wake
    )
  }
  func updatePlacement(_ p: NativeSurfacePlacement, for h: EmbeddedSurfaceHandle) {
    inner.updatePlacement(p, for: h)
  }
  func load(_ c: WebViewContent, in h: EmbeddedSurfaceHandle) throws(NativeSurfaceError) {
    try inner.load(c, in: h)
  }
  func goBack(in h: EmbeddedSurfaceHandle) { inner.goBack(in: h) }
  func goForward(in h: EmbeddedSurfaceHandle) { inner.goForward(in: h) }
  func reload(in h: EmbeddedSurfaceHandle) { inner.reload(in: h) }
  func evaluateJavaScript(_ s: String, in h: EmbeddedSurfaceHandle) {
    inner.evaluateJavaScript(s, in: h)
  }
  func navigationState(for h: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    inner.navigationState(for: h)
  }
  func pollScriptMessages(for h: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    inner.pollScriptMessages(for: h)
  }
  func captureSnapshot(
    for h: EmbeddedSurfaceHandle, maxWidth: Int, maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    await inner.captureSnapshot(for: h, maxWidth: maxWidth, maxHeight: maxHeight)
  }
  func destroySurface(_ h: EmbeddedSurfaceHandle) { inner.destroySurface(h) }
}

private final class RecordingParentSurfaceDriver: NativeSurfaceDriver {
  private let active = Mutex<Set<EmbeddedSurfaceHandle>>([])
  var backendName: String { "recording-custom" }
  var isAvailable: Bool { true }
  var activeCount: Int { active.withLock { $0.count } }

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    let h = EmbeddedSurfaceHandle(rawValue: 77)
    active.withLock { _ = $0.insert(h) }
    return h
  }
  func updatePlacement(_: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {}
  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }
  func destroySurface(_ h: EmbeddedSurfaceHandle) { active.withLock { _ = $0.remove(h) } }
}

private struct Phase49LiveRepresentable: NativeSurfaceRepresentable {
  let driver: RecordingParentSurfaceDriver
  let onMake: @Sendable (NativeSurfaceHandle?) -> Void
  let onDismantle: @Sendable () -> Void

  final class Coordinator {
    let onDismantle: @Sendable () -> Void
    init(_ onDismantle: @escaping @Sendable () -> Void) { self.onDismantle = onDismantle }
  }

  @AppActor
  func makeCoordinator() -> Coordinator { Coordinator(onDismantle) }

  @AppActor
  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  @AppActor
  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    onMake(context.parentWindow)
    return try context.driver.createSurface(parentWindow: context.parentWindow)
  }

  @AppActor
  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {}

  @AppActor
  static func dismantleSurface(
    _ handle: EmbeddedSurfaceHandle,
    coordinator: Coordinator,
    driver: any NativeSurfaceDriver
  ) {
    coordinator.onDismantle()
    driver.destroySurface(handle)
  }
}
