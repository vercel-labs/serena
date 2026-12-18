internal import SerenaAccessKit
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

extension DesktopWindowLoop {
  internal final class SessionClock: Sendable {
    private let clock = ContinuousClock()
    private let startInstant: Mutex<ContinuousClock.Instant>

    init() {
      self.startInstant = Mutex(clock.now)
    }

    func reset() {
      let now = clock.now
      startInstant.withLock { $0 = now }
    }

    func elapsedSeconds() -> Double {
      let start = startInstant.withLock { $0 }
      return DesktopWindowLoop.elapsedSeconds(since: start, clock: clock)
    }
  }
}

/// Thread-safe open-window request enqueued from `@AppActor` via `@Environment(\.openWindow)`
/// and drained on OS Thread 0 inside `DesktopWindowLoop`.
internal struct PendingOpenWindowRequest: Sendable {
  let id: String?
  let valueTypeID: ObjectIdentifier?
  let value: (any Sendable)?
  let reveal: Bool

  init(from request: OpenWindowRequest, reveal: Bool = false) {
    self.reveal = reveal
    self.id = request.id
    self.valueTypeID = request.valueTypeID
    self.value = request.value
  }
}

/// Thread-safe FIFO queue bridging `@Environment(\.openWindow)` calls on `@AppActor` to dynamic
/// window creation on OS Thread 0, waking Thread 0 strictly outside its internal mutex.
internal final class DesktopOpenWindowQueue: Sendable {
  private struct State: Sendable {
    var pending: [PendingOpenWindowRequest] = []
    var isClosed: Bool = false
  }

  private let state = Mutex(State())
  private let wakeHandle: any WindowWakeHandle

  internal init(wakeHandle: any WindowWakeHandle) {
    self.wakeHandle = wakeHandle
  }

  internal var hasPending: Bool {
    state.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  internal func enqueue(_ request: PendingOpenWindowRequest) {
    let shouldWake = state.withLock { current -> Bool in
      guard !current.isClosed else { return false }
      current.pending.append(request)
      return true
    }
    if shouldWake {
      wakeHandle.wake()
    }
  }

  internal func drain() -> [PendingOpenWindowRequest] {
    state.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [PendingOpenWindowRequest] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func close() {
    state.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
    }
  }
}

// MARK: - Dynamic Window Opening & Descriptor Resolution

extension DesktopWindowLoop {
  internal static func applyDevOverrides(
    _ overrides: SlimAppDevOverrides,
    to descriptors: [WindowSceneDescriptor]
  ) -> [WindowSceneDescriptor] {
    guard !overrides.isEmpty, !descriptors.isEmpty else { return descriptors }
    let secondary = SlimAppDevOverrides(colorScheme: overrides.colorScheme)
    return descriptors.enumerated().map { index, descriptor in
      index == 0 ? descriptor.applying(overrides) : descriptor.applying(secondary)
    }
  }

  internal static func applyDevThemeOverride(
    _ overrides: SlimAppDevOverrides,
    to catalog: SceneCatalog
  ) -> SceneCatalog {
    guard let scheme = overrides.colorScheme else { return catalog }
    var updated = catalog
    let themeOnly = SlimAppDevOverrides(colorScheme: scheme)
    updated.windows = catalog.windows.map { $0.applying(themeOnly) }
    return updated
  }

  internal static func applyHookOverrides(
    _ hooks: DesktopLoopHooks,
    to descriptors: [WindowSceneDescriptor]
  ) -> [WindowSceneDescriptor] {
    guard !descriptors.isEmpty else { return descriptors }
    let hasPrimary =
      hooks.initialTitle != nil || hooks.initialSize != nil || hooks.initialPresentMode != nil
    let hasShared = hooks.initialTheme != nil
    guard hasPrimary || hasShared else { return descriptors }
    return descriptors.enumerated().map { index, descriptor in
      let overrideTitle = index == 0 ? hooks.initialTitle : nil
      let overrideSize = index == 0 ? hooks.initialSize : nil
      let overridePresentMode = index == 0 ? hooks.initialPresentMode : nil
      let nextWidth = overrideSize.map { max($0.width, 1) } ?? descriptor.width
      let nextHeight = overrideSize.map { max($0.height, 1) } ?? descriptor.height
      return WindowSceneDescriptor(
        id: descriptor.id,
        title: overrideTitle ?? descriptor.title,
        width: nextWidth,
        height: nextHeight,
        minSize: descriptor.minSize,
        maxSize: descriptor.maxSize,
        resizable: descriptor.resizable,
        resizability: descriptor.resizability,
        drawsWhileInactive: descriptor.drawsWhileInactive,
        titlebarStyle: descriptor.titlebarStyle,
        decorations: descriptor.decorations,
        transparent: descriptor.transparent,
        behindWindowMaterial: descriptor.behindWindowMaterial,
        backdropMask: descriptor.backdropMask,
        themeResolver: descriptor.themeResolver,
        autoOpenOnLaunch: descriptor.autoOpenOnLaunch,
        isGroup: descriptor.isGroup,
        presentMode: overridePresentMode ?? descriptor.presentMode,
        explicitTheme: hooks.initialTheme ?? descriptor.explicitTheme,
        colorScheme: descriptor.colorScheme,
        themePreference: hooks.initialTheme != nil ? nil : descriptor.themePreference,
        provenance: descriptor.provenance,
        overlaySpec: descriptor.overlaySpec,
        contentSizing: descriptor.contentSizing,
        initiallyVisible: descriptor.initiallyVisible,
        isOverlayPanel: descriptor.isOverlayPanel,
        isSettings: descriptor.isSettings,
        chrome: descriptor.chrome,
        ownership: descriptor.ownership,
        onResignKey: descriptor.onResignKey,
        frameAutosaveName: descriptor.frameAutosaveName,
        valueTypeID: descriptor.valueTypeID,
        makeRoot: descriptor.makeRoot,
        makeRootForValue: descriptor.makeRootForValue,
        applyEnvironment: descriptor.applyEnvironment
      )
    }
  }

  internal static func makeSessionState(
    catalog: SceneCatalog,
    opened: [OpenedHostEntry],
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    sessionClock: SessionClock,
    activeWakeProxy: ActiveWakeProxy = ActiveWakeProxy(),
    shellServices: DesktopShellServicesRuntime? = nil
  ) -> SessionState {
    let openWindowQueue = DesktopOpenWindowQueue(wakeHandle: activeWakeProxy)
    let openWindowAction = OpenWindowAction { request in
      openWindowQueue.enqueue(PendingOpenWindowRequest(from: request))
    }
    let daemon = DesktopDaemonRuntime(
      catalog: catalog,
      activeWakeProxy: activeWakeProxy,
      options: options,
      hasCustomWindowFactory: windowFactory != nil,
      existingShellServices: shellServices
    )
    for entry in opened where entry.descriptor.isOverlayPanel {
      daemon.panelQueue.setVisibility(entry.descriptor.initiallyVisible, for: entry.descriptor.id)
    }
    let primaryDriver = opened.first?.host.videoDriverName ?? "daemon"
    return SessionState(
      options: options,
      hooks: hooks,
      controller: controller,
      activeWakeProxy: activeWakeProxy,
      statsStore: DesktopSessionStatsStore(
        windowsOpened: opened.count,
        videoDriver: primaryDriver
      ),
      channelRegistry: DesktopChannelRegistry(),
      workerErrorBox: DesktopErrorBox(),
      callbackErrorBox: DesktopErrorBox(),
      catalogWindows: sessionWindows(catalog, opened: opened),
      openWindowQueue: openWindowQueue,
      openWindowAction: openWindowAction,
      daemon: daemon,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      elapsedSeconds: { sessionClock.elapsedSeconds() }
    )
  }

  internal static func openAllHostsOnMainThread(
    descriptors: [WindowSceneDescriptor],
    usedIDs: inout Set<String>,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> [OpenedHostEntry] {
    var opened: [OpenedHostEntry] = []
    opened.reserveCapacity(descriptors.count)
    do {
      for (index, descriptor) in descriptors.enumerated() {
        let uniqueID = Self.allocateUniqueWindowID(descriptor.id, used: &usedIDs)
        let host = try Self.openHostForDescriptor(
          descriptor,
          options: options,
          scaleOverride: index == 0 ? hooks.initialScale : nil,
          windowFactory: windowFactory
        )
        opened.append(OpenedHostEntry(descriptor: descriptor, windowID: uniqueID, host: host))
      }
      return opened
    } catch {
      for entry in opened.reversed() {
        entry.host.close()
      }
      throw error
    }
  }

  /// SDL window properties are borrowed on Thread 0 even for software-rendered windows.
  /// A Cocoa window already has its parent handle and needs no Metal layer for embedding.
  internal static func surfaceHost(
    for host: any LiveWindowHost, session: SessionState
  ) -> NativeSurfaceReconciler {
    let descriptor: NativeSurfaceDescriptor?
    #if os(Linux) || os(Windows)
      switch host.videoDriverName {
      case "x11", "wayland", "windows":
        descriptor = extractNativeSurfaceOrNil(window: host)
      default:
        descriptor = nil
      }
    #else
      descriptor = nil
    #endif
    return NativeSurfaceReconciler(
      wakeHandle: session.activeWakeProxy, parentDescriptor: descriptor,
      monitor: host.nativeSurfaceMonitor)
  }

  internal static func swapchainSurface(
    _ host: any LiveWindowHost, _ reconciler: NativeSurfaceReconciler
  ) -> NativeSurfaceDescriptor? {
    reconciler.parentDescriptor ?? extractNativeSurfaceOrNil(window: host)
  }

  /// Opens a single OS window host on Thread 0 forwarding all declared size, resizability,
  /// decoration, transparency, overlay panel, and titlebar chrome constraints from `descriptor`.
  internal static func openHostForDescriptor(
    _ descriptor: WindowSceneDescriptor,
    options: DesktopLaunchOptions,
    scaleOverride: Float? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> any LiveWindowHost {
    #if os(Windows)
      // The taskbar and AccessKit observers must attach to a hidden HWND before first show.
      let effectiveVisible =
        (windowFactory != nil || options.videoDriverOverride != nil)
        && !options.enableAccessibility && options.visible && descriptor.initiallyVisible
    #else
      let effectiveVisible = options.visible && descriptor.initiallyVisible
    #endif
    var windowConfig = descriptor.makeWindowConfig(visible: effectiveVisible)
    if let scaleOverride, scaleOverride.isFinite, scaleOverride > 0.0 {
      windowConfig.scaleFactor = WindowConfig.sanitizeScale(scaleOverride)
    }
    if let windowFactory {
      let host = try windowFactory(windowConfig)
      if let overlaySpec = descriptor.overlaySpec {
        host.setOverlaySpec(overlaySpec)
      }
      if !effectiveVisible {
        host.setVisible(false)
      }
      if let autosave = descriptor.frameAutosaveName, !autosave.isEmpty {
        host.setFrameAutosaveName(autosave)
      }
      return host
    }
    let sdlHost = try SDL3WindowHost(
      config: windowConfig,
      visible: effectiveVisible,
      overlaySpec: descriptor.overlaySpec,
      videoDriverOverride: options.videoDriverOverride
    )
    if let autosave = descriptor.frameAutosaveName, !autosave.isEmpty {
      sdlHost.setFrameAutosaveName(autosave)
    }
    return sdlHost
  }

}

// MARK: - Dynamic window requests

extension DesktopWindowLoop {
  /// Resolves the declared `WindowSceneDescriptor` matching an `@Environment(\.openWindow)` call.
  internal static func resolveOpenWindowDescriptor(
    for request: PendingOpenWindowRequest,
    in catalogWindows: [WindowSceneDescriptor]
  ) -> WindowSceneDescriptor? {
    if let id = request.id, let valueTypeID = request.valueTypeID {
      return catalogWindows.first { $0.id == id && $0.valueTypeID == valueTypeID }
    }
    if let id = request.id {
      return catalogWindows.first { $0.id == id && $0.valueTypeID == nil }
    }
    if let valueTypeID = request.valueTypeID {
      return catalogWindows.first { $0.valueTypeID == valueTypeID }
    }
    return nil
  }

  /// Wires the synchronous OS modal live-resize watch hook so live resize enters
  /// `presentsWithTransaction` and dispatches live geometry updates without waiting for mouse-up.
  internal static func bindLiveResizeHandler(
    host: any LiveWindowHost,
    shellControls: DesktopShellControlStore,
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel
  ) {
    host.setLiveResizeHandler { inLiveResize, width, height in
      renderChannel.setPresentsWithTransaction(inLiveResize)
      if inLiveResize, let w = width, let h = height, w.isFinite && h.isFinite {
        shellControls.updateLiveResizeSize(logicalWidth: w, logicalHeight: h)
        appChannel.pushEvents([.liveResizeChange(true), .resize(width: w, height: h)])
      } else if !inLiveResize {
        appChannel.pushEvents([.liveResizeChange(false)])
      }
    }
  }
}

extension DesktopLifecycle {
  /// A panel request that opens a new host is a FIFO barrier. Frame, input-region and
  /// visibility changes behind it apply only after that panel finishes bootstrap.
  func processRequests(_ session: Session) {
    guard !hasPendingHostClosures else { return }
    if panelRequests.isEmpty { panelRequests = session.daemon.panelQueue.drain()[...] }
    while let request = panelRequests.popFirst() {
      if let id = DesktopWindowLoop.processPanelRequest(
        request, slots: activeSlots, session: session
      ) {
        let request = PendingOpenWindowRequest(from: OpenWindowRequest(id: id))
        spawn(request, reveal: true, session: session)
        if opening != nil || failure != nil { return }
      }
    }
    if openRequests.isEmpty { openRequests = session.openWindowQueue.drain()[...] }
    while let request = openRequests.popFirst() {
      spawn(request, reveal: request.reveal, session: session)
      if opening != nil || failure != nil { return }
    }
  }

  private func spawn(_ request: PendingOpenWindowRequest, reveal: Bool, session: Session) {
    guard !DesktopWindowLoop.shouldStopGlobal(session: session),
      let descriptor = DesktopWindowLoop.resolveOpenWindowDescriptor(
        for: request, in: session.catalogWindows)
    else { return }
    if let owner = descriptor.ownership, ownerHost(for: owner) == nil { return }
    if !descriptor.isGroup,
      let existing = activeSlots.first(where: {
        $0.context.descriptor.id == descriptor.id && !$0.context.descriptor.isGroup
          && !$0.context.shouldStop
      })
    {
      bringToFront(existing.context, session: session)
      return
    }

    let root: (@AppActor () -> AnyView)?
    if let parameterized = descriptor.makeRootForValue {
      guard let payload = request.value else { return }
      root = { parameterized(payload) ?? AnyView(EmptyView()) }
    } else {
      root = nil
    }
    do {
      let host = try openAndRegisterHost(for: descriptor)
      let id = DesktopWindowLoop.allocateUniqueWindowID(descriptor.id, used: &usedIDs)
      session.statsStore.incrementWindowsOpened()
      open(
        Entry(
          descriptor: descriptor, windowID: id, host: host,
          hostGeneration: allocateHostGeneration()),
        session: session, root: root, reveal: reveal)
    } catch {
      failure = error
      controller.requestStop()
    }
  }

  func open(
    _ entry: Entry, session: Session, root: (@AppActor () -> AnyView)? = nil, reveal: Bool = false
  ) {
    guard case .one(.open(let token)) = machine.send(.open) else { return }
    opening = entry
    DesktopWindowLoop.prepareSingleWindowSlot(
      descriptor: entry.descriptor, windowID: entry.windowID, hostGeneration: entry.hostGeneration,
      host: entry.host, makeRootOverride: root, session: session, commands: commands
    ) { [commands] context, hardware in
      commands.enqueue {
        $0.bootstrap(context, hardware: hardware, reveal: reveal, token: token, session: session)
      }
    }
  }

  private func bootstrap(
    _ context: DesktopWindowContext, hardware: Bool, reveal: Bool, token: Attempt, session: Session
  ) {
    guard case .one(.bootstrap(let attempt)) = machine.send(.opened(token)) else { return }
    let host = context.host
    let surface =
      hardware
      ? DesktopWindowLoop.swapchainSurface(host, context.nativeSurfaceReconciler) : nil
    context.appState.backdrop.install(on: host)
    let events = bootstrapEvents(for: context)
    startup = commands.launchTask { [commands, events] in
      do {
        if !context.shouldStop {
          try await session.hooks.onWindowBootstrap?(context.makeHandle())
        }
        try await DesktopWindowLoop.bootstrapWindow(
          context: context, surfaceDescriptor: surface, initialEvents: events)
        commands.enqueue {
          $0.didBootstrap(context, reveal: reveal, token: attempt, session: session)
        }
      } catch {
        commands.enqueue {
          $0.didBootstrap(context, reveal: reveal, token: attempt, session: session, error: error)
        }
      }
    }
  }

  private func didBootstrap(
    _ context: DesktopWindowContext, reveal: Bool, token: Attempt, session: Session,
    error: (any Error)? = nil
  ) {
    guard case .one(.activate(let phase)) = machine.send(.bootstrapped(token)) else { return }
    startup = nil
    opening = nil
    var slot = DesktopWindowSlot(context: context)
    if let error, !(error is CancellationError && context.shouldStop) {
      failure = error
    }
    if error != nil || context.shouldStop || context.host.windowState.hasPendingCloseRequest
      || context.descriptor.ownership.map({ ownerHost(for: $0) == nil }) == true
    {
      detach(slot, session: session, newest: true)
      return
    }
    if case .child(let id) = context.descriptor.ownership, context.host.windowState.isVisible {
      context.host.setParentWindow(ownerHost(for: .child(parentWindowID: id)))
    }
    DesktopWindowLoop.installWindowAccessibility(context)
    if context.descriptor.isOverlayPanel {
      session.daemon.panelQueue.setVisibility(
        context.descriptor.initiallyVisible, for: context.descriptor.id)
    }
    applyWindowCommands(context, session: session)
    slot.applyPendingShellUpdates()
    if phase == .active { activate(&slot, session: session) }
    activeSlots.append(slot)
    if reveal {
      _ = DesktopWindowLoop.setPanelVisible(
        true, id: context.descriptor.id, slots: activeSlots, session: session)
    }
  }

  func activate(_ slot: inout DesktopWindowSlot, session: Session) {
    let context = slot.context
    session.channelRegistry.register(
      windowID: context.windowID, appChannel: context.appChannel,
      renderChannel: context.renderChannel)
    DesktopWindowLoop.bindLiveResizeHandler(
      host: context.host, shellControls: context.shellControls, appChannel: context.appChannel,
      renderChannel: context.renderChannel)
    // The primary may have consumed this peer's wake while bootstrap was suspended.
    // Collect the inbox exactly at activation before entering another indefinite wait.
    var events = stagedEvents.removeValue(forKey: context.windowID) ?? []
    events += DesktopWindowLoop.drainPeerEvents(context.host)
    if !events.isEmpty {
      DesktopWindowLoop.forwardPumpedEventsAndState(events: events, slot: &slot)
    }
    MainThreadBridge.$local.withValue(commands) {
      slot.startWorkers(reportingTo: session.workerErrorBox)
    }
  }
}
