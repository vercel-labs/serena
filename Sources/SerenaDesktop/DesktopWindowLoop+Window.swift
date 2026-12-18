internal import SerenaA11y
internal import SerenaAccessKit
internal import SerenaCore
internal import SerenaDesktopServices
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaText
internal import SerenaUI
private import Synchronization

internal struct DesktopAppReadiness: Sendable {
  let needsCommit: Bool
  let hasUnobservedCommit: Bool
  let needsPresent: Bool
  let isCloseRequested: Bool
}

internal struct DesktopShellControls: Sendable {
  let semanticCommitID: UInt64
  let textInput: TextInputSessionState
  let textInputResetID: UInt64
  let activeCursorStyle: CursorStyle
  let windowDragRegions: [LayoutRect]
  let desiredContentSize: SIMD2<Float>?
  let nativeSurfacePlacements: [NativeSurfacePlacement]
}

internal struct DesktopBatchOutcome: Sendable {
  let closeRequested: Bool
  let surfaceResized: Bool
  let needsPresent: Bool
  let scenePhaseChanged: Bool
  let bringToFrontRequested: Bool
}

/// `@AppActor`-isolated per-window host driver keeping commit tracking and virtual-scroll
/// thresholds decoupled from the non-generic Thread-0 pump and `@RenderActor` pacer.
@AppActor
internal final class DesktopWindowAppState {
  internal let appHost: SerenaAppHost<AnyView>
  internal nonisolated let windowBridge: DesktopWindowBridge
  internal nonisolated let backdrop: DesktopBackdrop
  internal nonisolated let menus: DesktopWindowMenus
  internal let caretBlink = DesktopCaretBlink()
  internal nonisolated let renderPipeline: RenderPipeline
  private var lastObservedCommitID: UInt64 = 0
  private var inheritedRefreshHz: Double?
  private nonisolated let virtualScrollThresholds = Mutex<[NodeID: Double]>([:])
  private nonisolated let activeKeyframesFlag = Mutex<Bool>(false)

  internal init(
    appHost: SerenaAppHost<AnyView>, inheritedRefreshHz: Double?,
    windowBridge: DesktopWindowBridge = DesktopWindowBridge(),
    backdrop: DesktopBackdrop = DesktopBackdrop(), menus: DesktopWindowMenus = DesktopWindowMenus()
  ) {
    self.windowBridge = windowBridge
    self.backdrop = backdrop
    self.menus = menus
    self.inheritedRefreshHz = inheritedRefreshHz
    self.appHost = appHost
    self.renderPipeline = appHost.pipeline
    self.activeKeyframesFlag.withLock { $0 = appHost.hasActiveKeyframeAnimators }
  }

  internal func syncRefreshRate(_ hz: Double) {
    guard let inheritedRefreshHz, hz != inheritedRefreshHz else { return }
    appHost.applySceneEnvironment { $0.displayRefreshHz = hz }
    self.inheritedRefreshHz = hz
  }

  internal nonisolated func virtualScrollThresholdSnapshot() -> [NodeID: Double] {
    virtualScrollThresholds.withLock { $0 }
  }

  internal nonisolated func hasActiveKeyframesSnapshot() -> Bool {
    activeKeyframesFlag.withLock { $0 }
  }

  internal func isUsingHardwareGPU() async -> Bool {
    await appHost.isUsingHardwareGPU
  }

  internal func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode,
    transparent: Bool = false
  ) async throws {
    try await appHost.attachWindowSurface(
      descriptor, width: width, height: height, presentMode: presentMode, transparent: transparent
    )
  }

  internal func clearWakeAndDetachSurface() async {
    menus.close()
    appHost.markWindowClosed()
    appHost.cancelAllLifecycleTasks()
    appHost.flushAppStorage()
    appHost.teardownNativeSurfaces()
    appHost.setOnWakeNeeded(nil)
    await renderPipeline.setLiveWakeHandler(nil)
    await renderPipeline.closeWindowResources()
  }

  internal func setNativeSurfaceParentWindow(_ handle: NativeSurfaceHandle?) {
    appHost.nativeSurfaceParentWindow = handle
  }

  internal func queryReadiness() -> DesktopAppReadiness {
    let installed = backdrop.consume(on: appHost)
    return DesktopAppReadiness(
      needsCommit: installed && appHost.needsCommit,
      hasUnobservedCommit: appHost.session.commitCount != lastObservedCommitID,
      needsPresent: appHost.needsPresent,
      isCloseRequested: appHost.isCloseRequested
    )
  }

  internal func queryShellControls(for descriptor: WindowSceneDescriptor) -> DesktopShellControls {
    let desired = appHost.measureDesiredContentSize(
      for: descriptor.contentSizing,
      minSize: descriptor.minSize,
      maxSize: descriptor.maxSize
    )
    return DesktopShellControls(
      semanticCommitID: lastObservedCommitID,
      textInput: appHost.activeTextInputSession,
      textInputResetID: appHost.activeTextInputResetID,
      activeCursorStyle: appHost.activeCursorStyle,
      windowDragRegions: appHost.windowDragRegions(),
      desiredContentSize: desired,
      nativeSurfacePlacements: appHost.nativeSurfacePlacements
    )
  }

  internal func dispatchBatch(
    _ events: [HostEvent],
    textInputResetID: UInt64 = 0,
    elapsedSeconds: @escaping @Sendable () -> Double
  ) async throws -> DesktopBatchOutcome {
    let coalesced =
      appHost.interceptsScrollEvents ? events : DesktopWindowLoop.coalesceScrollEvents(events)
    var closeRequested = false
    var surfaceResized = false
    var scenePhaseChanged = false
    for event in coalesced {
      // An earlier event in this very batch may have switched the active document.
      if event.belongsToTextInputSession, textInputResetID != appHost.activeTextInputResetID {
        continue
      }
      caretBlink.observe(event)
      try await appHost.dispatch(event, at: elapsedSeconds(), inDesktopBatch: true)
      switch event {
      case .focusChange(let focused):
        windowBridge.focusChanged(focused)
      case .closeRequested:
        closeRequested = true
      case .resize, .scaleChange:
        surfaceResized = true
      case .scenePhaseChange:
        scenePhaseChanged = true
      default:
        break
      }
    }
    return DesktopBatchOutcome(
      closeRequested: closeRequested || appHost.isCloseRequested,
      surfaceResized: surfaceResized,
      needsPresent: appHost.needsPresent,
      scenePhaseChanged: scenePhaseChanged,
      bringToFrontRequested: appHost.consumeBringToFrontRequested()
    )
  }

  internal func dispatchAccessibilityActions(_ actions: [AccessKitIncomingAction]) async -> Int {
    var dispatched = 0
    for action in actions {
      let value = action.stringValue ?? action.numericValue.map { String($0) }
      if await appHost.invokeSemanticAction(action.action, on: action.targetID, value: value) {
        dispatched += 1
      }
    }
    return dispatched
  }

  internal func commitScene(
    at timestamp: Double,
    collectSemanticTree: Bool
  ) async -> SemanticTree? {
    backdrop.consume(on: appHost)
    let commitID = await appHost.commit(at: timestamp)
    publishVirtualScrollThresholds()
    let changed = commitID > 0 && commitID != lastObservedCommitID
    if commitID > 0 {
      lastObservedCommitID = commitID
    }
    return (collectSemanticTree && changed) ? appHost.semanticTree : nil
  }

  internal func consumeUnobservedSemanticTree(collectSemanticTree: Bool) -> SemanticTree? {
    let commitID = appHost.session.commitCount
    guard commitID > 0 && commitID != lastObservedCommitID else { return nil }
    lastObservedCommitID = commitID
    publishVirtualScrollThresholds()
    return collectSemanticTree ? appHost.semanticTree : nil
  }

  internal func consumePendingPresent() -> Bool {
    appHost.consumeNeedsPresent()
  }

  internal func syncVirtualScrollIfNeeded() async {
    await appHost.syncVirtualScrollOffsetsIfNeeded()
  }

  internal func drainMotionCompletions() async {
    await appHost.drainMotionCompletions()
  }

  internal func stepActiveKeyframesIfNeeded(at timestamp: Double) async -> Bool {
    let advanced = await appHost.stepActiveKeyframesIfNeeded(at: timestamp)
    publishVirtualScrollThresholds()
    return advanced
  }

  private func publishVirtualScrollThresholds() {
    let next = appHost.virtualScrollSyncThresholds
    virtualScrollThresholds.withLock { $0 = next }
    let hasKeyframes = appHost.hasActiveKeyframeAnimators
    activeKeyframesFlag.withLock { $0 = hasKeyframes }
  }
}

/// Immutable, `Sendable` per-window runtime context shared across Thread 0, `@AppActor`, and
/// `@RenderActor` lanes.
internal final class DesktopWindowContext: Sendable {
  let displayMonitor: SystemDisplayMonitor?
  let windowID: String
  let hostGeneration: UInt64
  let descriptor: WindowSceneDescriptor
  let host: any LiveWindowHost
  let appState: DesktopWindowAppState
  let shellControls: DesktopShellControlStore
  let appChannel: DesktopAppWorkChannel
  let renderChannel: DesktopRenderSignalChannel
  let a11yBridge: DesktopAccessibilityBridge?
  let nativeSurfaceReconciler: NativeSurfaceReconciler
  let controller: DesktopAppController
  let statsStore: DesktopSessionStatsStore
  let options: DesktopLaunchOptions
  let displayLinkPacer: DisplayLinkPacer
  let elapsedSeconds: @Sendable () -> Double
  private let hardwareSurfaceFlag = Mutex(false)

  init(
    displayMonitor: SystemDisplayMonitor? = nil,
    windowID: String,
    hostGeneration: UInt64 = 0,
    descriptor: WindowSceneDescriptor,
    host: any LiveWindowHost,
    appState: DesktopWindowAppState,
    shellControls: DesktopShellControlStore,
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel,
    a11yBridge: DesktopAccessibilityBridge?,
    nativeSurfaceReconciler: NativeSurfaceReconciler = NativeSurfaceReconciler(),
    controller: DesktopAppController,
    statsStore: DesktopSessionStatsStore,
    options: DesktopLaunchOptions,
    displayLinkPacer: DisplayLinkPacer = DisplayLinkPacer(useNativeDisplayLink: false),
    elapsedSeconds: @escaping @Sendable () -> Double
  ) {
    self.displayMonitor = displayMonitor
    self.windowID = windowID
    self.hostGeneration = hostGeneration
    self.descriptor = descriptor
    self.host = host
    self.appState = appState
    self.shellControls = shellControls
    self.appChannel = appChannel
    self.renderChannel = renderChannel
    self.a11yBridge = a11yBridge
    self.nativeSurfaceReconciler = nativeSurfaceReconciler
    self.controller = controller
    self.statsStore = statsStore
    self.options = options
    self.displayLinkPacer = displayLinkPacer
    self.elapsedSeconds = elapsedSeconds
  }

  var usedHardwareSurface: Bool {
    hardwareSurfaceFlag.withLock { $0 }
  }

  func markHardwareSurfaceAttached() {
    hardwareSurfaceFlag.withLock { $0 = true }
    statsStore.markUsedHardwareSurface()
  }

  func makeHandle() -> DesktopWindowHandle {
    DesktopWindowHandle(
      windowID: windowID,
      controller: controller,
      host: host,
      appHost: appState.appHost,
      accessibilityBridge: a11yBridge
    )
  }
}

// MARK: - Per-Window Startup & Bootstrap

extension DesktopWindowLoop {
  @AppActor
  internal static func startWindowAppState(
    descriptor: WindowSceneDescriptor,
    width: Int,
    height: Int,
    safeAreaInsets: EdgeInsets,
    scale: Float,
    preferNativeWebGPU: Bool,
    clipboard: any ClipboardStore,
    drops: (any NativeDropBridge)? = nil,
    displayOptions: AccessibilityDisplayOptions = .init(),
    systemTheme: HostTheme? = nil,
    wake: (any WindowWakeHandle)? = nil,
    application: DesktopWindowApplication? = nil,
    openWindowAction: OpenWindowAction,
    windowBridge: DesktopWindowBridge = DesktopWindowBridge(),
    panelController: PanelController = .default,
    togglePanelAction: TogglePanelAction = .default,
    globalShortcuts: GlobalShortcutCenter = GlobalShortcutCenter(
      driver: MockGlobalShortcutDriver()),
    displayRefreshHz: Double = 60.0,
    shellServices: DesktopShellServicesRuntime? = nil,
    nativeSurfaceReconciler: NativeSurfaceReconciler? = nil,
    parentWindow: NativeSurfaceHandle? = nil,
    makeRootOverride: (@AppActor () -> AnyView)? = nil,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel
  ) async -> (DesktopWindowAppState, Bool) {
    let fallback = systemTheme.map { Theme.preset(for: ColorScheme($0)) } ?? .light
    let baseTheme = hooks.initialTheme ?? descriptor.preferredTheme(fallback: fallback)
    let menus = DesktopWindowMenus(wake: wake)
    @Sendable func applyServices(to env: inout EnvironmentValues) {
      env.applyDisplayOptions(displayOptions)
      if let application { env.setActivationPolicy = application.setActivationPolicy }
      env.openWindow = openWindowAction
      env.panelController = panelController
      env.togglePanel = togglePanelAction
      env.globalShortcuts = globalShortcuts
      env.displayRefreshHz = displayRefreshHz
      shellServices?.apply(to: &env)
      menus.bind(
        to: &env,
        canPresent: parentWindow?.isNull == false
          && !(env.nativeMenus.driver is UnsupportedNativeMenuDriver))
    }
    var previewEnv = EnvironmentValues(theme: baseTheme)
    applyServices(to: &previewEnv)
    let overrides = previewEnv.applyingDisplayOverrides { env in
      if let reduced = hooks.initialReducedMotion { env.reducedMotion = reduced }
      descriptor.applyEnvironment(&env)
      hooks.applyEnvironment?(&env)
    }
    if hooks.initialTheme == nil, let resolve = descriptor.themeResolver {
      previewEnv.theme = resolve(previewEnv.colorScheme, previewEnv.increaseContrast)
    }
    let backdrop = DesktopBackdrop(
      descriptor: descriptor, reduced: previewEnv.reduceTransparency, wake: wake,
      channel: appChannel)
    let appHost = await SerenaAppHost.start(
      root: makeRootOverride?() ?? descriptor.makeRoot(), width: width, height: height,
      safeAreaInsets: safeAreaInsets, scale: scale, theme: previewEnv.theme,
      reducedMotion: previewEnv.reducedMotion,
      preferNativeWebGPU: preferNativeWebGPU,
      traceLaunch: hooks.traceLaunch ?? "serena",
      traceHz: hooks.traceHz ?? 120.0,
      fontResolutionPolicy: .asyncNonBlocking,
      transparent: backdrop.initialTransparency,
      appStorageProvider: shellServices?.appStorageProvider
    )
    appHost.attachNativeSurfaceReconciler(nativeSurfaceReconciler, parentWindow: parentWindow)
    if let layer = nativeSurfaceReconciler?.frontChromeLayer,
      let monitor = nativeSurfaceReconciler?.monitor
    {
      await appHost.pipeline.attachFrontChrome(layer: layer) { monitor.presentChrome($0) }
    } else if let reconciler = nativeSurfaceReconciler, reconciler.parentDescriptor != nil {
      await appHost.pipeline.attachFrontChrome(layer: nil) { [weak reconciler] in
        reconciler?.presentChrome($0)
      }
    }
    appHost.onSettingsShortcut = application?.openSettings
    appHost.onSettingsEscape = application?.dismissSettings
    appHost.displayOverrides = overrides
    appHost.themeResolver = descriptor.themeResolver
    appHost.onReduceTransparency = { backdrop.setReduced($0) }
    let windowController = windowBridge.controller(for: appHost)
    appHost.applySceneEnvironment { env in
      applyServices(to: &env)
      env.reducedMotion = hooks.initialReducedMotion ?? displayOptions.reducedMotion
      env.setBehindWindowMaterial = SetBehindWindowMaterialAction { backdrop.request($0, mask: $1) }
      env.windowController = windowController
      descriptor.applyEnvironment(&env)
      hooks.applyEnvironment?(&env)
    }
    appHost.clipboard = clipboard
    appHost.nativeDropBridge = drops
    appHost.setOnWakeNeeded { appChannel.signalDirty() }
    await appHost.pipeline.setLiveWakeHandler { renderChannel.signalLiveValueChanged() }
    let appState = DesktopWindowAppState(
      appHost: appHost, inheritedRefreshHz: overrides.refreshRate ? nil : displayRefreshHz,
      windowBridge: windowBridge, backdrop: backdrop, menus: menus
    )
    let isHardware = await appState.isUsingHardwareGPU()
    return (appState, isHardware)
  }
}
