import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization

@testable import SerenaDesktop
@testable import SerenaUI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

/// Shared wake signal modeling a single OS Thread-0 event queue across multiple mock windows.
internal final class SharedMockQueueWake: Sendable {
  private let waiters = Mutex<[@Sendable () -> Void]>([])

  func register(_ wake: @escaping @Sendable () -> Void) {
    waiters.withLock { $0.append(wake) }
  }

  func notifyAll() {
    let callbacks = waiters.withLock { $0 }
    for callback in callbacks {
      callback()
    }
  }
}

/// Pure-Swift cross-platform mock `LiveWindowHost` for deterministic desktop loop tests.
internal final class MockDesktopWindowHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var queue: [HostEvent] = []
    var pendingWake: Bool = false
    var presentCount: Int = 0
    var waitCallCount: Int = 0
    var sawNegativeTimeoutWait: Bool = false
    var closeCount: Int = 0
    var textInputActive: Bool = false
    var imeEvents: [String] = []
    var cursorHistory: [CursorStyle] = []
    var dragRegionsHistory: [[LayoutRect]] = []
    var raiseCount: Int = 0
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: MockDesktopWindowHost?
    func wake() { owner?.signalWake() }
  }

  let videoDriverName: String
  let nativeWindowHandle: NativeSurfaceHandle?
  let initialConfig: WindowConfig
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()
  private let sharedWake: SharedMockQueueWake?
  private let onRaise: (@Sendable () -> Void)?
  private let onBeforeClose: (@Sendable () -> Void)?
  let windowActions = Mutex<[WindowAction]>([])
  let installMaterial = Mutex<(@Sendable (BehindWindowMaterial) -> Bool)?>(nil)

  init(
    config: WindowConfig,
    videoDriverName: String = "mock",
    nativeWindowHandle: NativeSurfaceHandle? = nil,
    initialSafeAreaInsets: EdgeInsets = .zero,
    sharedWake: SharedMockQueueWake? = nil,
    onBeforeClose: (@Sendable () -> Void)? = nil,
    onRaise: (@Sendable () -> Void)? = nil
  ) {
    self.videoDriverName = videoDriverName
    self.nativeWindowHandle = nativeWindowHandle
    self.initialConfig = config
    self.state = Mutex(
      State(
        windowState: WindowState(config: config, safeAreaInsets: initialSafeAreaInsets)
      )
    )
    self.sharedWake = sharedWake
    self.onRaise = onRaise
    self.onBeforeClose = onBeforeClose
    if let sharedWake {
      sharedWake.register { [weak self] in
        self?.signalWake()
      }
    }
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }

  var presentCount: Int { state.withLock { $0.presentCount } }
  var waitCallCount: Int { state.withLock { $0.waitCallCount } }
  var sawNegativeTimeoutWait: Bool { state.withLock { $0.sawNegativeTimeoutWait } }
  var closeCount: Int { state.withLock { $0.closeCount } }
  var imeEvents: [String] { state.withLock { $0.imeEvents } }
  var cursorHistory: [CursorStyle] { state.withLock { $0.cursorHistory } }
  var dragRegionsHistory: [[LayoutRect]] { state.withLock { $0.dragRegionsHistory } }
  var latestDragRegions: [LayoutRect] { state.withLock { $0.dragRegionsHistory.last ?? [] } }
  var raiseCount: Int { state.withLock { $0.raiseCount } }

  func signalWake() {
    state.withLock { $0.pendingWake = true }
  }

  func pollEvents() -> [HostEvent] {
    drainLocked()
  }

  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    state.withLock { current in
      current.waitCallCount += 1
      if timeoutMilliseconds < 0 {
        current.sawNegativeTimeoutWait = true
      }
    }
    if timeoutMilliseconds == 0 {
      return drainLocked()
    }
    let clock = ContinuousClock()
    let deadline: ContinuousClock.Instant? =
      timeoutMilliseconds > 0
      ? clock.now.advanced(by: .milliseconds(Int(timeoutMilliseconds)))
      : nil
    while true {
      let ready = state.withLock { current in
        !current.windowState.isOpen || !current.queue.isEmpty || current.pendingWake
      }
      if ready {
        return drainLocked()
      }
      if let deadline, clock.now >= deadline {
        return []
      }
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        _ = usleep(1_000)
      #elseif os(Windows)
        Sleep(1)
      #endif
    }
  }

  func enqueueSynthetic(_ event: HostEvent) {
    let shouldNotify = state.withLock { current -> Bool in
      guard current.windowState.isOpen else { return false }
      current.queue.append(event)
      current.pendingWake = true
      return true
    }
    if shouldNotify {
      sharedWake?.notifyAll()
    }
  }

  func present(framebuffer _: HostFramebuffer) {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = false
      current.presentCount += 1
    }
  }

  func requestRedraw() {
    state.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = true
      current.pendingWake = true
    }
    sharedWake?.notifyAll()
  }

  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }

  func setBehindWindowMaterial(
    _ material: BehindWindowMaterial, cornerRadius _: Float, mask _: BackdropMask?,
    transparent _: Bool
  ) -> Bool {
    installMaterial.withLock { $0 }?(material) ?? false
  }

  func setCursor(_ style: CursorStyle) {
    state.withLock { $0.cursorHistory.append(style) }
  }
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func setDragRegions(_ regions: [LayoutRect]) {
    state.withLock { $0.dragRegionsHistory.append(regions) }
  }
  func setVisible(_ visible: Bool) {
    state.withLock { $0.windowState.isVisible = visible }
  }

  func raise() {
    state.withLock { $0.raiseCount += 1 }
    onRaise?()
  }
  func startTextInput() {
    state.withLock { current in
      current.textInputActive = true
      current.imeEvents.append("start")
    }
  }
  func stopTextInput() {
    state.withLock { current in
      current.textInputActive = false
      current.imeEvents.append("stop")
    }
  }
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {
    state.withLock { $0.imeEvents.append("area") }
  }

  func close() {
    onBeforeClose?()
    state.withLock { current in
      current.windowState.isOpen = false
      current.pendingWake = true
      current.closeCount += 1
    }
  }

  private func drainLocked() -> [HostEvent] {
    state.withLock { current in
      current.pendingWake = false
      guard current.windowState.isOpen else { return [] }
      let drained = current.queue
      current.queue.removeAll(keepingCapacity: true)
      for event in drained {
        switch event {
        case .resize(let width, let height):
          current.windowState.width = width
          current.windowState.height = height
          current.windowState.needsRedraw = true
        case .scaleChange(let scale):
          current.windowState.scaleFactor = scale
          current.windowState.needsRedraw = true
        case .closeRequested:
          current.windowState.hasPendingCloseRequest = true
        case .safeAreaChange(let insets):
          current.windowState.safeAreaInsets = insets
          current.windowState.needsRedraw = true
        case .liveResizeChange(let active):
          current.windowState.isInLiveResize = active
        case .focusChange(let focused):
          current.windowState.isFocused = focused
        default:
          break
        }
      }
      return drained
    }
  }
}

@AppActor
@Observable
internal final class LoopCounterModel {
  var clicks = 0
}

internal struct LoopCounterView: View {
  let model: LoopCounterModel
  let buttonKey: String
  let labelKey: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: labelKey) {
        Text("Clicks: \(model.clicks)")
          .id(labelKey)
      }
      Button("Tap") {
        model.clicks += 1
      }
      .id(buttonKey)
    }
    .padding(16)
  }
}

internal struct SingleWindowLoopApp: App {
  let model = LoopCounterModel()

  var body: some Scene {
    Window("Single Loop", id: "single", width: 320, height: 200) {
      LoopCounterView(model: model, buttonKey: "tap-btn", labelKey: "tap-label")
    }
  }
}

internal struct MultiWindowLoopApp: App {
  let primaryModel = LoopCounterModel()
  let inspectorModel = LoopCounterModel()

  var body: some Scene {
    Window("Primary", id: "primary", width: 320, height: 200) {
      LoopCounterView(model: primaryModel, buttonKey: "primary-btn", labelKey: "primary-label")
    }
    Window("Inspector", id: "inspector", width: 320, height: 200) {
      LoopCounterView(
        model: inspectorModel, buttonKey: "inspector-btn", labelKey: "inspector-label"
      )
    }
    .preferredColorScheme(.dark)
  }
}

internal struct DuplicateIDWindowsApp: App {
  var body: some Scene {
    Window("Alpha") { Text("A") }
    Window("Beta") { Text("B") }
  }
}

internal struct NamedOnlyApp: App {
  var body: some Scene {
    NamedScene("catalog-preview") {
      Text("Fallback Preview").id("fallback-text")
    }
    .defaultSize(width: 480, height: 320)
  }
}

internal struct EmptyLoopApp: App {
  var body: some Scene {}
}

internal enum TestWindowError: Error, Equatable {
  case secondWindowFailed
  case callbackFailed
}

internal func waitUntilDesktopCondition(
  timeoutMilliseconds: Int = 15_000,
  _ condition: @Sendable () async -> Bool
) async -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: .milliseconds(timeoutMilliseconds))
  while clock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}

internal func clickDesktopButton(
  key: String,
  handle: DesktopWindowHandle
) async -> Bool {
  let rect = await handle.appHost.explainLayout(key: key)?.finalRect
  guard let rect else { return false }
  let pt = SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  handle.host.enqueueSynthetic(.pointer(PointerEvent(position: pt, button: .primary, phase: .down)))
  handle.host.enqueueSynthetic(.pointer(PointerEvent(position: pt, button: .primary, phase: .up)))
  return true
}

/// Dedicated non-cooperative OS thread runner mirroring real OS Thread 0 so synchronous
/// `DesktopAppLauncher.run` tests never block Swift's cooperative thread pool on 4-vCPU CI hosts.
internal actor DedicatedDesktopTestThread {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func run<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
    try work()
  }
}

internal func runOffCooperativePool<T: Sendable>(
  name: String = "test.desktop.loop",
  _ work: @escaping @Sendable () throws -> T
) async throws -> T {
  let thread = DedicatedDesktopTestThread(name: name)
  defer { thread.executor.stop() }
  return try await thread.run(work)
}
