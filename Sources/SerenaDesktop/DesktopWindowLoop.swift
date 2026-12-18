internal import SerenaAccessKit
internal import SerenaCore
internal import SerenaDesktopServices
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

/// Slim OS Thread-0 multi-window desktop loop coordinating per-window `LiveWindowHost` event
/// pumping, decoupled `@AppActor` `SerenaAppHost<AnyView>` lanes, and shared `@RenderActor`
/// swapchain presentation with zero polling timers and strict reverse teardown.
internal enum DesktopWindowLoop {
  internal struct OpenedHostEntry: Sendable {
    let descriptor: WindowSceneDescriptor
    let windowID: String
    let host: any LiveWindowHost
    let hostGeneration: UInt64

    init(
      descriptor: WindowSceneDescriptor,
      windowID: String,
      host: any LiveWindowHost,
      hostGeneration: UInt64 = 0
    ) {
      self.descriptor = descriptor
      self.windowID = windowID
      self.host = host
      self.hostGeneration = hostGeneration
    }
  }

  internal struct SessionState: Sendable {
    let options: DesktopLaunchOptions
    let hooks: DesktopLoopHooks
    let controller: DesktopAppController
    let activeWakeProxy: ActiveWakeProxy
    let statsStore: DesktopSessionStatsStore
    let channelRegistry: DesktopChannelRegistry
    let workerErrorBox: DesktopErrorBox
    let callbackErrorBox: DesktopErrorBox
    let catalogWindows: [WindowSceneDescriptor]
    let openWindowQueue: DesktopOpenWindowQueue
    let openWindowAction: OpenWindowAction
    let daemon: DesktopDaemonRuntime
    let windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
    let accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?
    let elapsedSeconds: @Sendable () -> Double
  }

  internal static func run<A: App>(
    makeApp: @escaping @AppActor () async throws -> A,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    try DesktopAppLauncher.run(
      options: options, controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory
    ) {
      let resolved = try await ResolvedApp(makeApp)
      return DesktopLaunchPlan(
        catalog: resolved.catalog, hooks: hooks, onWindowsReady: onWindowsReady
      ) { stats in
        withExtendedLifetime(resolved) { stats }
      }
    }
  }

  internal static func runCatalog(
    _ catalog: SceneCatalog,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    try DesktopAppLauncher.run(
      options: options, controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory
    ) {
      DesktopLaunchPlan(catalog: catalog, hooks: hooks, onWindowsReady: onWindowsReady) { $0 }
    }
  }
}

// MARK: - Startup & Multi-Window Pump Loop

extension DesktopWindowLoop {
  /// A scene factory need not capture the non-Sendable application that owns its state.
  @AppActor
  private final class ResolvedApp<A: App> {
    private let app: A
    nonisolated let catalog: SceneCatalog

    init(_ makeApp: @AppActor () async throws -> A) async throws {
      let app = try await makeApp()
      self.app = app
      self.catalog = AppSceneCatalog.resolve(app)
    }
  }

  internal static func prepareSingleWindowSlot(
    descriptor: WindowSceneDescriptor,
    windowID: String,
    hostGeneration: UInt64 = 0,
    host: any LiveWindowHost,
    makeRootOverride: (@AppActor () -> AnyView)?,
    session: SessionState,
    commands: any DesktopCommandSink,
    complete: @escaping @Sendable (DesktopWindowContext, Bool) -> Void
  ) {
    let ws = host.windowState
    let width = Self.sanitizeDimension(ws.width, fallback: descriptor.width)
    let height = Self.sanitizeDimension(ws.height, fallback: descriptor.height)
    let appChannel = DesktopAppWorkChannel()
    let renderChannel = DesktopRenderSignalChannel()
    let shellControls = DesktopShellControlStore(
      initialWindowState: ws, wakeHandle: session.activeWakeProxy
    )
    let nativeSurfaceReconciler = Self.surfaceHost(for: host, session: session)
    let drops = installNativeTransfers(host)
    let preferNativeWebGPU = session.options.preferNativeWebGPU
    let application = DesktopWindowApplication(
      session: session, descriptor: descriptor, controls: shellControls)
    let openWindowAction = session.openWindowAction
    let panelController = session.daemon.panelController
    let togglePanelAction = session.daemon.togglePanelAction
    let globalShortcuts = session.daemon.shortcutCenter
    let window = host.nativeWindowHandle ?? nativeSurfaceReconciler.parentWindow
    let pacer =
      session.options.displayLinkPacerFactory?(window)
      ?? DisplayLinkPacer(useNativeDisplayLink: host.videoDriverName == "cocoa", window: window)
    pacer.updateEnvironment(isFocused: ws.isFocused, now: session.elapsedSeconds())
    let displayRefreshHz = pacer.maximumRefreshHz
    let shellServices = session.daemon.shellServices
    shellServices.feedback.observeTaskbar(on: host)
    let hooks = session.hooks
    let monitor = SystemDisplayMonitor.install(driver: host.videoDriverName) {
      appChannel.pushEvents([$0])
    }
    let a11yBridge = Self.makeAccessibilityBridge(
      enableAccessibility: session.options.enableAccessibility,
      driverFactory: session.accessKitDriverFactory,
      appChannel: appChannel
    )
    let windowBridge = DesktopWindowBridge(
      geometry: host.windowGeometry(), wake: session.activeWakeProxy,
      onResignKey: descriptor.onResignKey)
    let clipboard = host.clipboard
    commands.launchTask {
      let (appState, isHardware) = await Self.startWindowAppState(
        descriptor: descriptor, width: width, height: height, safeAreaInsets: ws.safeAreaInsets,
        scale: ws.scaleFactor, preferNativeWebGPU: preferNativeWebGPU, clipboard: clipboard,
        drops: drops, displayOptions: monitor?.initial ?? .init(),
        systemTheme: monitor.map { $0.theme ?? ws.theme }, wake: session.activeWakeProxy,
        application: application, openWindowAction: openWindowAction, windowBridge: windowBridge,
        panelController: panelController,
        togglePanelAction: togglePanelAction, globalShortcuts: globalShortcuts,
        displayRefreshHz: displayRefreshHz, shellServices: shellServices,
        nativeSurfaceReconciler: nativeSurfaceReconciler,
        parentWindow: window, makeRootOverride: makeRootOverride,
        hooks: hooks, appChannel: appChannel, renderChannel: renderChannel
      )

      let context = DesktopWindowContext(
        displayMonitor: monitor, windowID: windowID, hostGeneration: hostGeneration,
        descriptor: descriptor, host: host, appState: appState,
        shellControls: shellControls, appChannel: appChannel, renderChannel: renderChannel,
        a11yBridge: a11yBridge, nativeSurfaceReconciler: nativeSurfaceReconciler,
        controller: session.controller, statsStore: session.statsStore, options: session.options,
        displayLinkPacer: pacer, elapsedSeconds: session.elapsedSeconds
      )
      complete(context, isHardware)
    }
  }

  private static func makeAccessibilityBridge(
    enableAccessibility: Bool,
    driverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    appChannel: DesktopAppWorkChannel
  ) -> DesktopAccessibilityBridge? {
    guard enableAccessibility else { return nil }
    let a11yWake = DesktopChannelWakeHandle { appChannel.signalA11yActions() }
    if let driverFactory {
      guard let driver = driverFactory() else { return nil }
      return DesktopAccessibilityBridge(driver: driver, ownsDriver: false, wakeHandle: a11yWake)
    }
    return DesktopAccessibilityBridge(
      driver: AccessKitLiveDriver(), ownsDriver: true, wakeHandle: a11yWake
    )
  }

  internal static func launchReadyCallbackIfNeeded(
    slots: [DesktopWindowSlot],
    controller: DesktopAppController,
    onPrimaryHostReady: (
      @AppActor @Sendable (SerenaAppHost<AnyView>, DesktopAppController) async throws -> Void
    )?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?,
    callbackErrorBox: DesktopErrorBox
  ) -> Task<Void, Never>? {
    guard onPrimaryHostReady != nil || onWindowsReady != nil else { return nil }
    let handles = slots.map { $0.context.makeHandle() }
    return startSessionTask(controller: controller, reportingTo: callbackErrorBox) {
      if let onPrimaryHostReady, let primary = handles.first {
        try await onPrimaryHostReady(primary.appHost, controller)
      }
      if let onWindowsReady {
        try await onWindowsReady(handles)
      }
    }
  }
}

// MARK: - Native Event Pump & Fair Turn Coordination

extension DesktopLifecycle {
  struct PumpTarget {
    let windowID: String
    let host: any LiveWindowHost
    let generation: UInt64

    var identity: DesktopPrimaryIdentity {
      DesktopPrimaryIdentity(windowID: windowID, host: host, generation: generation)
    }
  }

  var idleWakeHandle: any WindowWakeHandle {
    if let mainLoop {
      return MainLoopReasonWakeHandle(sink: mainLoop.wakeSink, reason: .command)
    }
    #if os(macOS)
      if nativeSession { return MacCocoaDaemonWakeHandle() }
    #endif
    return gate
  }

  /// SDL owns the process queue from host creation through teardown, including while
  /// launch or shutdown hooks are suspended. A closed host cannot pump for its peers.
  var pumpTarget: PumpTarget? {
    func slotTarget(_ slots: [DesktopWindowSlot], allowCustomHost: Bool = false) -> PumpTarget? {
      for slot in slots {
        let context = slot.context
        guard allowCustomHost || context.host is any DesktopDisplaySourceHost,
          context.host.windowState.isOpen
        else { continue }
        return PumpTarget(
          windowID: context.windowID, host: context.host, generation: context.hostGeneration)
      }
      return nil
    }
    if let active = slotTarget(activeSlots, allowCustomHost: machine.state.isLive) {
      return active
    }
    if let opening, opening.host is any DesktopDisplaySourceHost, opening.host.windowState.isOpen {
      return PumpTarget(
        windowID: opening.windowID, host: opening.host, generation: opening.hostGeneration)
    }
    if let retiring = slotTarget(closing) ?? slotTarget(draining) { return retiring }
    for entry in initialHosts
    where entry.host is any DesktopDisplaySourceHost && entry.host.windowState.isOpen {
      return PumpTarget(
        windowID: entry.windowID, host: entry.host, generation: entry.hostGeneration)
    }
    return nil
  }

  /// Only window state and close signals are meaningful before the first layout. Keep
  /// user input in arrival order ahead of events that arrive during surface attachment.
  func bootstrapEvents(for context: DesktopWindowContext) -> [HostEvent] {
    let host = context.host
    var events = stagedEvents.removeValue(forKey: context.windowID) ?? []
    if activeSlots.isEmpty {
      if mainLoop != nil, let sourceHost = host as? any DesktopDisplaySourceHost {
        events +=
          sourceHost.drainDesktopNonBlockingBatch(
            maxBatch: DesktopTurnPlanner.defaultNativeEventBatchLimit
          ).events
      } else {
        events += host.pollEvents()
      }
    } else {
      events += DesktopWindowLoop.drainPeerEvents(host)
    }
    observeQuit(host)
    var startup: [HostEvent] = []
    for event in events {
      switch event {
      case .resize, .scaleChange, .liveResizeChange, .focusChange, .themeChange,
        .accessibilityDisplayChange, .safeAreaChange, .scenePhaseChange, .closeRequested:
        startup.append(event)
      default:
        stagedEvents[context.windowID, default: []].append(event)
      }
    }
    return startup
  }

  private func observeQuit(_ host: any LiveWindowHost) {
    guard !controller.isStopRequested, (host as? SDL3WindowHost)?.isQuitRequested == true else {
      return
    }
    controller.requestStop()
  }

  func drainNativeEventBatch(expectedPrimary: DesktopPrimaryIdentity?) -> Bool {
    guard let target = pumpTarget else { return false }
    if let expectedPrimary, target.identity != expectedPrimary {
      return false
    }
    guard target.host.windowState.isOpen else { return false }

    let events: [HostEvent]
    var hasMore = false
    if let sourceHost = target.host as? any DesktopDisplaySourceHost {
      let batch = sourceHost.drainDesktopNonBlockingBatch(
        maxBatch: DesktopTurnPlanner.defaultNativeEventBatchLimit)
      events = batch.events
      hasMore = batch.hasMorePending
    } else {
      events = target.host.pollEvents()
      hasMore = (target.host as? any BufferedMultiWindowHost)?.hasBufferedEvents == true
    }
    observeQuit(target.host)
    let peerHasMore = deliverOrStageEvents(events, from: target)
    return hasMore || peerHasMore
  }

  @discardableResult
  private func deliverOrStageEvents(_ events: [HostEvent], from target: PumpTarget) -> Bool {
    let activeIndex = activeSlots.firstIndex {
      $0.context.windowID == target.windowID && $0.context.hostGeneration == target.generation
    }
    guard machine.state.isLive, let activeIndex else {
      guard !events.isEmpty else { return false }
      if case .tearingDown = machine.state { return false }
      func matches(_ entry: Entry) -> Bool {
        entry.windowID == target.windowID && entry.hostGeneration == target.generation
      }
      if activeIndex != nil || opening.map(matches) == true || initialHosts.contains(where: matches)
      {
        stagedEvents[target.windowID, default: []].append(contentsOf: events)
      }
      return false
    }
    var peerHasMore = false
    for index in activeSlots.indices {
      let context = activeSlots[index].context
      guard !context.shouldStop, context.host.windowState.isOpen else { continue }
      let batch = index == activeIndex ? events : DesktopWindowLoop.drainPeerEvents(context.host)
      DesktopWindowLoop.forwardPumpedEventsAndState(events: batch, slot: &activeSlots[index])
      if index != activeIndex,
        (context.host as? any BufferedMultiWindowHost)?.hasBufferedEvents == true
      {
        peerHasMore = true
      }
    }
    return peerHasMore
  }

  func makeTurnInput(
    previousPrimary: DesktopPrimaryIdentity?,
    currentPrimary: PumpTarget?,
    providerTimeoutCap: Int32?,
    nativeBatchHasMore: Bool
  ) -> DesktopTurnPlanner.Input {
    let isLive = machine.state.isLive
    let isAvailableActive = machine.state == .available(.active)
    let canProcessRequests = isAvailableActive && !hasPendingHostClosures
    let hasShellUpdates =
      isLive
      && (activeSlots.contains { $0.hasPendingShellUpdates }
        || (session?.daemon.applicationRequests.hasPendingPolicy == true)
        || (canProcessRequests && session?.daemon.applicationRequests.hasPendingReopen == true))
    let hasOpenURLs =
      isLive && !activeSlots.isEmpty && (session?.daemon.shellServices.hasPendingOpenURLs == true)
    let hasOpenRequests =
      canProcessRequests
      && ((session?.openWindowQueue.hasPending == true) || !openRequests.isEmpty)
    let hasPanelRequests =
      canProcessRequests
      && ((session?.daemon.panelQueue.hasPending == true) || !panelRequests.isEmpty)
    let usesMacCocoa: Bool
    #if os(macOS)
      usesMacCocoa = nativeSession && mainLoop == nil
    #else
      usesMacCocoa = false
    #endif
    return DesktopTurnPlanner.Input(
      hasSession: session != nil,
      isLive: isLive,
      isAvailableActive: isAvailableActive,
      hasStartupTask: startup != nil,
      isStopRequested: controller.isStopRequested,
      hasPendingStopOrLifecycleWork: hasPendingStopOrLifecycleWork(),
      isReadyToExit: outcome != nil && !commands.hasPending && !hasPendingRetirements,
      maxDurationSeconds: session?.options.maxDurationSeconds,
      elapsedSeconds: session?.elapsedSeconds() ?? 0,
      previousPrimary: previousPrimary,
      currentPrimary: currentPrimary?.identity,
      hasPendingCommands: commands.hasQueuedCommands,
      hasBufferedWindowEvents: isLive && DesktopWindowLoop.hasBufferedEvents(in: activeSlots),
      hasPendingWindowBridgeRequests: isLive
        && activeSlots.contains { $0.context.appState.windowBridge.hasPending },
      hasPendingShellUpdates: hasShellUpdates,
      hasPendingOpenURLs: hasOpenURLs,
      hasPendingOpenWindowRequests: hasOpenRequests,
      hasPendingPanelRequests: hasPanelRequests,
      hasPendingNativeBacklog: hasPendingNativeBacklog(
        for: currentPrimary, nativeBatchHasMore: nativeBatchHasMore),
      hasPendingRetirements: hasPendingRetirementTransition,
      hasActiveOverlayFade: activeSlots.contains { $0.context.host.hasActiveOverlayFade },
      providerTimeoutCapMilliseconds: providerTimeoutCap,
      hasActiveMainLoop: mainLoop != nil,
      usesMacCocoaRunLoop: usesMacCocoa
    )
  }

  func hasPreSleepWorkOrChange(expectedPrimary: DesktopPrimaryIdentity?) -> Bool {
    let input = makeTurnInput(
      previousPrimary: expectedPrimary,
      currentPrimary: pumpTarget,
      providerTimeoutCap: nil,
      nativeBatchHasMore: false
    )
    return input.previousPrimary != input.currentPrimary
      || DesktopTurnPlanner.hasRunnableWork(input)
  }

  private func hasPendingNativeBacklog(
    for primary: PumpTarget?,
    nativeBatchHasMore: Bool
  ) -> Bool {
    if nativeBatchHasMore { return true }
    guard mainLoop != nil, let primary, primary.host.windowState.isOpen else { return false }
    if let sourceHost = primary.host as? any DesktopDisplaySourceHost,
      sourceHost.hasNonEmptyDesktopDisplayBacklog
    {
      return true
    }
    return false
  }

  private func hasPendingStopOrLifecycleWork() -> Bool {
    guard outcome == nil else { return false }
    guard let session else {
      if controller.isStopRequested, let startup, !startup.isCancelled {
        return true
      }
      return false
    }
    guard machine.state != .finished else { return false }
    if case .tearingDown = machine.state { return false }
    let stopping = failure != nil || DesktopWindowLoop.shouldStopGlobal(session: session)
    let openingClosing = opening.map { controller.isCloseRequested(for: $0.windowID) } == true
    if stopping || openingClosing {
      if let opening, opening.host.windowState.isVisible { return true }
      if let startup, !startup.isCancelled { return true }
    }
    if stopping {
      if case .available = machine.state { return true }
      return !activeSlots.isEmpty
    }
    if machine.state.isLive || machine.state == .available(.startup) {
      if activeSlots.contains(where: {
        $0.context.shouldStop
          || ($0.workersTask == nil && $0.context.host.windowState.hasPendingCloseRequest)
      }) {
        return true
      }
    }
    guard case .available(let mode) = machine.state else { return false }
    if !closing.isEmpty || mode == .startup { return true }
    return mode == .active && canExitAfterLastClose(session)
  }

  func waitForEvents(
    previousPrimary: DesktopPrimaryIdentity?,
    providerTimeoutCap: Int32?,
    nativeBatchHasMore: Bool,
    turnEpoch: UInt64?
  ) {
    let currentPrimary = pumpTarget
    let input = makeTurnInput(
      previousPrimary: previousPrimary,
      currentPrimary: currentPrimary,
      providerTimeoutCap: providerTimeoutCap,
      nativeBatchHasMore: nativeBatchHasMore
    )
    let plan = DesktopTurnPlanner.plan(input)
    switch plan.strategy {
    case .stopDueToDurationExpiry:
      controller.requestStop()
    case .continueImmediately:
      return
    case .waitMainLoop(let timeout):
      waitOnMainLoop(
        timeoutMilliseconds: timeout,
        shouldRecordIdleWait: plan.shouldRecordIdleWait,
        expectedPrimary: currentPrimary?.identity,
        turnEpoch: turnEpoch
      )
    case .waitPrimaryHost(let timeout):
      guard let currentPrimary else { return }
      if plan.shouldRecordIdleWait { session?.statsStore.incrementIdleWaits() }
      let events = currentPrimary.host.waitEvents(timeoutMilliseconds: timeout)
      observeQuit(currentPrimary.host)
      deliverOrStageEvents(events, from: currentPrimary)
    case .waitMacCocoaAppLoop(let timeout):
      if plan.shouldRecordIdleWait { session?.statsStore.incrementIdleWaits() }
      #if os(macOS)
        DesktopAppRunLoop.waitAppEvents(timeoutMilliseconds: timeout)
      #endif
    case .waitDaemonGate(let timeout):
      if plan.shouldRecordIdleWait { session?.statsStore.incrementIdleWaits() }
      gate.wait(timeoutMilliseconds: timeout)
    }
  }
}
