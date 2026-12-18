package import SerenaA11y
package import SerenaAccessKit
package import SerenaCore
package import SerenaHost
public import SerenaHostSPI
package import SerenaRender
internal import SerenaRuntime
public import SerenaUI
private import Synchronization

extension App {
  /// Synchronous OS Thread-0 entry point launching this application's declared scenes.
  @available(*, noasync, message: "Launch from synchronous main on OS Thread 0.")
  public nonisolated static func main() throws {
    let makeApp: @AppActor () -> Self = { Self() }
    try DesktopAppLauncher.launch(makeApp: makeApp)
  }
}

/// Structured launch errors emitted by `DesktopAppLauncher`.
public enum DesktopAppError: Error, Sendable, Equatable, CustomStringConvertible {
  case noScenesDeclared
  case invalidConfiguration(String)

  public var description: String {
    switch self {
    case .noScenesDeclared:
      return "Application declared no Window, WindowGroup, or NamedScene entries."
    case .invalidConfiguration(let detail):
      return "Invalid desktop launch configuration: \(detail)"
    }
  }
}

/// Telemetry summary returned when a desktop application window session exits cleanly.
package struct DesktopWindowStats: Sendable, Equatable {
  package let windowsOpened: Int
  package let framesPresented: Int
  package let eventsDispatched: Int
  package let idleWaits: Int
  package let usedHardwareSurface: Bool
  package let videoDriver: String
  /// Encoded semantic changes, including snapshots held pending native activation.
  package let a11yUpdatesSubmitted: Int
  /// Encoded changes for which no native adapter was attached.
  package let a11yHeadlessDeliveries: Int
  /// Full activation snapshots and subsequent updates consumed by native adapters.
  package let a11yNativeDeliveries: Int
  package let a11yActionsDispatched: Int

  package init(
    windowsOpened: Int,
    framesPresented: Int,
    eventsDispatched: Int,
    idleWaits: Int,
    usedHardwareSurface: Bool,
    videoDriver: String,
    a11yUpdatesSubmitted: Int = 0,
    a11yHeadlessDeliveries: Int = 0,
    a11yNativeDeliveries: Int = 0,
    a11yActionsDispatched: Int = 0
  ) {
    self.windowsOpened = windowsOpened
    self.framesPresented = framesPresented
    self.eventsDispatched = eventsDispatched
    self.idleWaits = idleWaits
    self.usedHardwareSurface = usedHardwareSurface
    self.videoDriver = videoDriver
    self.a11yUpdatesSubmitted = a11yUpdatesSubmitted
    self.a11yHeadlessDeliveries = a11yHeadlessDeliveries
    self.a11yNativeDeliveries = a11yNativeDeliveries
    self.a11yActionsDispatched = a11yActionsDispatched
  }
}

/// Thread-safe handle allowing tests, signals, or background tasks to wake Thread 0, close a
/// specific open window, or request graceful application shutdown without lock inversion.
package final class DesktopAppController: Sendable {
  private struct State: Sendable {
    var stopRequested: Bool = false
    var pendingWindowCloses: Set<String> = []
    var wakeHandle: (any WindowWakeHandle)?
    var onStop: (@Sendable () -> Void)?
  }

  private let state = Mutex(State())

  package init() {}

  /// Whether `requestStop()` has been called on this controller.
  package var isStopRequested: Bool {
    state.withLock { $0.stopRequested }
  }

  /// Requests graceful exit of all open windows and immediately wakes OS Thread 0.
  package func requestStop() {
    let (wakeHandle, onStop): ((any WindowWakeHandle)?, (@Sendable () -> Void)?) = state.withLock {
      current in
      current.stopRequested = true
      return (current.wakeHandle, current.onStop)
    }
    onStop?()
    wakeHandle?.wake()
  }

  /// Requests closing only the window matching `windowID`, keeping sibling windows alive.
  package func requestClose(windowID: String) {
    let wakeHandle = state.withLock { current -> (any WindowWakeHandle)? in
      current.pendingWindowCloses.insert(windowID)
      return current.wakeHandle
    }
    wakeHandle?.wake()
  }

  /// Wakes OS Thread 0 from an idle `waitEvents` sleep without stopping the application.
  package func wake() {
    let wakeHandle = state.withLock { $0.wakeHandle }
    wakeHandle?.wake()
  }

  internal func attach(
    wakeHandle: any WindowWakeHandle,
    onStop: (@Sendable () -> Void)? = nil
  ) {
    let (alreadyStopped, hasPendingClose): (Bool, Bool) = state.withLock { current in
      current.wakeHandle = wakeHandle
      current.onStop = onStop
      return (current.stopRequested, !current.pendingWindowCloses.isEmpty)
    }
    if alreadyStopped {
      onStop?()
      wakeHandle.wake()
    } else if hasPendingClose {
      wakeHandle.wake()
    }
  }

  internal func detach() {
    state.withLock { current in
      current.wakeHandle = nil
      current.onStop = nil
    }
  }

  internal func isCloseRequested(for windowID: String) -> Bool {
    state.withLock { $0.pendingWindowCloses.contains(windowID) }
  }

  internal func clearCloseRequest(for windowID: String) {
    state.withLock { _ = $0.pendingWindowCloses.remove(windowID) }
  }
}

/// Session policies applied to every window opened by ``DesktopAppLauncher``.
public struct DesktopLaunchOptions: Sendable {
  public var credentialStorePolicy = CredentialStorePolicy()
  public var launcherPolicy = DesktopLauncherPolicy()

  public init(
    credentialStorePolicy: CredentialStorePolicy = .init(),
    launcherPolicy: DesktopLauncherPolicy = .init()
  ) {
    self.init(preferNativeWebGPU: true)
    self.credentialStorePolicy = credentialStorePolicy
    self.launcherPolicy = launcherPolicy
  }

  package var preferNativeWebGPU: Bool
  package var visible: Bool
  package var videoDriverOverride: String?
  package var enableAccessibility: Bool
  package var maxFrames: Int?
  package var maxDurationSeconds: Double?
  package var trayDriverFactory: (@Sendable () -> any SystemTrayDriver)?
  package var shortcutDriverFactory: (@Sendable () -> any GlobalShortcutDriver)?
  package var displayLinkPacerFactory: (@Sendable (NativeSurfaceHandle?) -> DisplayLinkPacer)?
  package var onShortcutCenterReady: (@Sendable (GlobalShortcutCenter) -> Void)?
  package var appMetadata: AppMetadata?
  package var appStorageProvider: (any AppStorageProvider)?
  package var useMockLaunchContext: Bool

  package init(
    preferNativeWebGPU: Bool = true,
    visible: Bool = true,
    videoDriverOverride: String? = nil,
    enableAccessibility: Bool = true,
    maxFrames: Int? = nil,
    maxDurationSeconds: Double? = nil,
    trayDriverFactory: (@Sendable () -> any SystemTrayDriver)? = nil,
    shortcutDriverFactory: (@Sendable () -> any GlobalShortcutDriver)? = nil,
    displayLinkPacerFactory: (@Sendable (NativeSurfaceHandle?) -> DisplayLinkPacer)? = nil,
    onShortcutCenterReady: (@Sendable (GlobalShortcutCenter) -> Void)? = nil,
    appMetadata: AppMetadata? = nil,
    appStorageProvider: (any AppStorageProvider)? = nil,
    useMockLaunchContext: Bool = false
  ) {
    self.preferNativeWebGPU = preferNativeWebGPU
    self.visible = visible
    self.videoDriverOverride = videoDriverOverride
    self.enableAccessibility = enableAccessibility
    self.maxFrames = maxFrames
    self.maxDurationSeconds = maxDurationSeconds
    self.trayDriverFactory = trayDriverFactory
    self.shortcutDriverFactory = shortcutDriverFactory
    self.displayLinkPacerFactory = displayLinkPacerFactory
    self.onShortcutCenterReady = onShortcutCenterReady
    self.appMetadata = appMetadata
    self.appStorageProvider = appStorageProvider
    self.useMockLaunchContext = useMockLaunchContext
  }
}

/// Package-internal lifecycle and override hooks allowing `SerenaAppTooling` and test harnesses to
/// attach inspector servers, hot-token watchers, scene switchers, and explicit launch overrides
/// directly onto `DesktopWindowLoop` without duplicating the OS Thread-0 event loop.
package struct DesktopLoopHooks: Sendable {
  package var initialTitle: String?
  package var initialSize: (width: Int, height: Int)?
  package var initialScale: Float?
  package var initialTheme: Theme?
  package var initialReducedMotion: Bool?
  package var initialPresentMode: SurfacePresentMode?
  package var traceLaunch: String?
  package var traceHz: Double?
  package var applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)?
  /// Per-window SDK setup, including dynamically opened scenes. Input stays quarantined
  /// until this callback and the first frame have finished.
  package var onWindowBootstrap: (@AppActor @Sendable (DesktopWindowHandle) async throws -> Void)?
  /// Runs while Thread 0 pumps events and before workers receive their first batch.
  package var onBeforeEventLoopStart:
    (@Sendable ([DesktopWindowHandle], DesktopAppController) async throws -> Void)?
  package var onPrimaryHostReady:
    (@AppActor @Sendable (SerenaAppHost<AnyView>, DesktopAppController) async throws -> Void)?
  /// Shut down services after cancellation, before joining ready callbacks. Do not wait for
  /// a callback that is itself waiting for service shutdown.
  package var onAfterEventLoopExit: (@Sendable () async -> Void)?

  package init(
    initialTitle: String? = nil,
    initialSize: (width: Int, height: Int)? = nil,
    initialScale: Float? = nil,
    initialTheme: Theme? = nil,
    initialReducedMotion: Bool? = nil,
    initialPresentMode: SurfacePresentMode? = nil,
    traceLaunch: String? = nil,
    traceHz: Double? = nil,
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)? = nil,
    onWindowBootstrap: (@AppActor @Sendable (DesktopWindowHandle) async throws -> Void)? = nil,
    onBeforeEventLoopStart: (
      @Sendable ([DesktopWindowHandle], DesktopAppController) async throws -> Void
    )? = nil,
    onPrimaryHostReady: (
      @AppActor @Sendable (SerenaAppHost<AnyView>, DesktopAppController) async throws -> Void
    )? = nil,
    onAfterEventLoopExit: (@Sendable () async -> Void)? = nil
  ) {
    self.initialTitle = initialTitle
    self.initialSize = initialSize
    self.initialScale = initialScale
    self.initialTheme = initialTheme
    self.initialReducedMotion = initialReducedMotion
    self.initialPresentMode = initialPresentMode
    self.traceLaunch = traceLaunch
    self.traceHz = traceHz
    self.applyEnvironment = applyEnvironment
    self.onWindowBootstrap = onWindowBootstrap
    self.onBeforeEventLoopStart = onBeforeEventLoopStart
    self.onPrimaryHostReady = onPrimaryHostReady
    self.onAfterEventLoopExit = onAfterEventLoopExit
  }
}

/// Live per-window handle passed to `onWindowsReady` and `DesktopLoopHooks` callbacks for
/// inspection, live scene switching, and input driving.
package struct DesktopWindowHandle: Sendable {
  package let windowID: String
  package let controller: DesktopAppController
  package let host: any LiveWindowHost
  package let appHost: SerenaAppHost<AnyView>
  private weak var accessibilityBridge: DesktopAccessibilityBridge?

  /// Window-wrapped tree accepted by the accessibility adapter, independent of native activation.
  package var submittedAccessibility: (sequence: UInt64, tree: SemanticTree)? {
    accessibilityBridge?.submittedSnapshot
  }

  internal init(
    windowID: String,
    controller: DesktopAppController,
    host: any LiveWindowHost,
    appHost: SerenaAppHost<AnyView>,
    accessibilityBridge: DesktopAccessibilityBridge?
  ) {
    self.windowID = windowID
    self.controller = controller
    self.host = host
    self.appHost = appHost
    self.accessibilityBridge = accessibilityBridge
  }
}

/// Synchronous OS Thread-0 launcher powering `App.main()` with zero server or CLI dependencies.
public enum DesktopAppLauncher {
  /// Launches the application produced by `makeApp` synchronously on OS Thread 0.
  /// The desktop event loop services main-actor work while the app factory suspends.
  @available(*, noasync, message: "Launch from synchronous main on OS Thread 0.")
  public static func launch<A: App>(
    makeApp: @escaping @AppActor () async throws -> A, options: DesktopLaunchOptions = .init()
  ) throws {
    _ = try run(makeApp: makeApp, options: options)
  }

  package static func validateLaunchContext(nativeWindow: Bool) throws(DesktopAppError) {
    guard MainThreadAwaiter.canBlockForLaunch(nativeWindow: nativeWindow) else {
      throw .invalidConfiguration(
        "Launch from synchronous main on OS Thread 0, outside Swift tasks.")
    }
    #if os(macOS)
      if nativeWindow && DesktopAppRunLoop.isRunning {
        throw .invalidConfiguration(
          "Launch from synchronous main before entering the macOS run loop or a queued callback.")
      }
    #endif
  }

  /// Runs the declarative multi-window desktop loop synchronously on the calling OS thread,
  /// evaluating `makeApp` and `App.body` strictly on `@AppActor` and rendering on `@RenderActor`.
  @discardableResult
  package static func run<A: App>(
    makeApp: @escaping @AppActor () async throws -> A,
    options: DesktopLaunchOptions = DesktopLaunchOptions(),
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController = DesktopAppController(),
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)? = nil,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)? = nil
  ) throws -> DesktopWindowStats {
    try DesktopWindowLoop.run(
      makeApp: makeApp,
      options: options,
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      onWindowsReady: onWindowsReady
    )
  }

  /// Runs a single root-view closure synchronously on OS Thread 0 via `DesktopWindowLoop`,
  /// allowing tooling runners (`SerenaAppRunner`) to share the exact multi-lane desktop runtime.
  @discardableResult
  package static func runSingleWindow<Root: View>(
    id: String = "main",
    title: String = "Serena",
    width: Int = 800,
    height: Int = 600,
    options: DesktopLaunchOptions = DesktopLaunchOptions(),
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController = DesktopAppController(),
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)? = nil,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)? = nil,
    makeRoot: @escaping @AppActor () -> Root
  ) throws -> DesktopWindowStats {
    return try run(
      catalog: singleWindowCatalog(
        id: id, title: title, width: width, height: height, hooks: hooks, makeRoot: makeRoot
      ),
      options: options,
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      onWindowsReady: onWindowsReady
    )
  }

  package static func singleWindowCatalog<Root: View>(
    id: String, title: String, width: Int, height: Int, hooks: DesktopLoopHooks,
    makeRoot: @escaping @AppActor () -> Root
  ) -> SceneCatalog {
    let descriptor = WindowSceneDescriptor(
      id: id,
      title: hooks.initialTitle ?? title,
      width: max(hooks.initialSize?.width ?? width, 1),
      height: max(hooks.initialSize?.height ?? height, 1),
      isGroup: false,
      presentMode: hooks.initialPresentMode ?? .fifo,
      explicitTheme: hooks.initialTheme,
      makeRoot: { AnyView(makeRoot()) },
      applyEnvironment: { _ in }
    )
    return SceneCatalog(windows: [descriptor])
  }

  /// Runs exactly the scene graph used to populate the tooling registry.
  @discardableResult
  package static func run(
    catalog: SceneCatalog,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks,
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)? = nil,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    try DesktopWindowLoop.runCatalog(
      catalog,
      options: options,
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      onWindowsReady: onWindowsReady
    )
  }
}
