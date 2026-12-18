package import SerenaAccessKit
internal import SerenaCore
internal import SerenaDesktopServices
private import SerenaGPU
internal import SerenaHost
package import SerenaHostSPI
internal import SerenaRuntime
package import SerenaUI

/// Resolution, native launch and optional reporting share the same top-level event loop.
package struct DesktopLaunchPlan<Output: Sendable>: Sendable {
  let catalog: SceneCatalog
  let hooks: DesktopLoopHooks
  let onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  let report: @Sendable (DesktopWindowStats) async -> Output

  package init(
    catalog: SceneCatalog,
    hooks: DesktopLoopHooks,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?,
    report: @escaping @Sendable (DesktopWindowStats) async -> Output
  ) {
    self.catalog = catalog
    self.hooks = hooks
    self.onWindowsReady = onWindowsReady
    self.report = report
  }
}

extension DesktopAppLauncher {
  package static func run<Output: Sendable>(
    options: DesktopLaunchOptions = DesktopLaunchOptions(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)? = nil,
    resolve: @escaping @Sendable () async throws -> DesktopLaunchPlan<Output>
  ) throws -> Output {
    try DesktopWindowLoop.validateOptions(options)
    let nativeSession = !options.useMockLaunchContext
    if nativeSession {
      try validateLaunchContext(nativeWindow: true)
      try DesktopMainLoopPlatform.validateRequestedDriver(options.videoDriverOverride)
    }
    let mainLoop = try makeNativeMainLoopIfNeeded(
      nativeSession: nativeSession, controller: controller)
    defer { mainLoop?.shutdown() }
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    DesktopOSDrivers.registerDefaultFactories()
    let loop = DesktopLifecycle<Output>(
      options: options, controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory, nativeSession: nativeSession,
      mainLoop: mainLoop)
    return try MainThreadBridge.withSession(loop.commands, nativeSession: loop.nativeSession) {
      try loop.run(resolve)
    }
  }
}

/// Thread 0 exclusively owns this object. Tasks return a command with an attempt token
/// rather than retaining the loop or borrowing any of its mutable state.
internal final class DesktopLifecycle<Output: Sendable> {
  typealias Session = DesktopWindowLoop.SessionState
  typealias Entry = DesktopWindowLoop.OpenedHostEntry
  let options: DesktopLaunchOptions
  let controller: DesktopAppController
  let windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  let accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?
  let nativeSession: Bool
  let mainLoop: (any DesktopMainLoopOwner)?
  let commands = DesktopThreadCommands<Output>()
  private let launchURLBridge: MacOpenURLBridge?
  private let useLiveOSDrivers: Bool
  let gate = DaemonWakeGate()
  let clock = DesktopWindowLoop.SessionClock()
  var machine = StateMachineRunner<SessionLifecycleMachine>(initialState: .idle)
  var plan: DesktopLaunchPlan<Output>?
  var session: Session?
  var application: DesktopApplicationSession?
  var outcome: Result<Output, any Error>?
  var failure: (any Error)?
  var startup: Task<Void, Never>?
  var callback: Task<Void, Never>?
  var usedIDs: Set<String> = []
  var initialHosts: ArraySlice<Entry> = []
  var opening: Entry?
  var stagedEvents: [String: [HostEvent]] = [:]
  var activeSlots: [DesktopWindowSlot] = []
  var closing: [DesktopWindowSlot] = []
  var draining: [DesktopWindowSlot] = []
  var panelRequests: ArraySlice<PanelControlRequest> = []
  var openRequests: ArraySlice<PendingOpenWindowRequest> = []
  var nextHostGeneration: UInt64 = 0
  var registeredDisplaySources: [ObjectIdentifier: RegisteredDisplaySource] = [:]
  var deferredCloseHosts: [any LiveWindowHost] = []
  var deferredLeaseReleaseHosts: [any DesktopDisplaySourceHost] = []
  var retirementInitiatedThisTurn = false

  init(
    options: DesktopLaunchOptions, controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    launchURLBridge: MacOpenURLBridge? = nil,
    nativeSession: Bool? = nil,
    mainLoop: (any DesktopMainLoopOwner)? = nil
  ) {
    self.nativeSession = nativeSession ?? !options.useMockLaunchContext
    self.mainLoop = mainLoop
    useLiveOSDrivers =
      options.videoDriverOverride == nil && windowFactory == nil
      && options.trayDriverFactory == nil && options.shortcutDriverFactory == nil
    self.launchURLBridge = launchURLBridge ?? (useLiveOSDrivers ? MacOpenURLBridge() : nil)
    self.options = options
    self.controller = controller
    self.windowFactory = windowFactory
    self.accessKitDriverFactory = accessKitDriverFactory
  }

  func run(_ resolve: @escaping @Sendable () async throws -> DesktopLaunchPlan<Output>)
    throws -> Output
  {
    defer {
      commands.abortPendingForShutdown()
      cleanupMainLoopOnExit()
      application?.shutdown()
      launchURLBridge?.uninstall()
      controller.detach()
      commands.wake.setPrimary(nil)
    }
    guard case .one(.resolve(let token)) = machine.send(.launch) else {
      throw DesktopAppError.invalidConfiguration("Desktop session has already started")
    }
    installMainLoopIntegrationIfNeeded()
    // The first Cocoa wait can deliver kAEGetURL before the catalog and its schemes exist.
    // Share the bounded native inbox with the shell and defer validation until resolution.
    launchURLBridge?.install { [commands] in commands.wake.wake() }
    attachControllerToSessionWake()
    startup = commands.launchTask { [commands] in
      do {
        let plan = try await resolve()
        commands.enqueue { $0.prepare(plan, token: token) }
      } catch {
        commands.enqueue { $0.outcome = .failure(error) }
      }
    }
    while true {
      if let result = executeFairDesktopTurn() {
        return try result.get()
      }
    }
  }

  private func executeFairDesktopTurn() -> Result<Output, any Error>? {
    let initialPrimary = pumpTarget
    let initialIdentity = initialPrimary?.identity
    retirementInitiatedThisTurn = false

    publishActiveWakeDestination(initialPrimary)
    if let mainLoop {
      if case .modeUnavailable = mainLoop.serviceReadyMainJobs() {
        handleMainLoopModeUnavailable()
      }
    }
    let turnEpoch = mainLoop?.captureEpochAndConsumeReasons().epoch
    // Commands and advancement can enter nested native loops (e.g. menu tracking).
    // Only SDK operations and the tasks we launch inherit this session.
    for command in commands.drainSlice(maxCount: DesktopTurnPlanner.defaultCommandSliceLimit) {
      command(self)
    }
    closeDeferredHostsIfReady()
    if let session {
      advance(session)
    } else if controller.isStopRequested {
      startup?.cancel()
    }
    closeDeferredHostsIfReady()

    let providerTimeoutCap = serviceDueProviders()
    if let outcome, commands.finish(), !hasPendingRetirements {
      closeDeferredHostsIfReady()
      return outcome
    }

    var nativeBatchHasMore = false
    if mainLoop != nil {
      nativeBatchHasMore = drainNativeEventBatch(expectedPrimary: initialIdentity)
      #if os(Windows) && canImport(Dispatch)
        finishWindowsMessages()
      #endif
      closeDeferredHostsIfReady()
    }
    waitForEvents(
      previousPrimary: initialIdentity,
      providerTimeoutCap: providerTimeoutCap,
      nativeBatchHasMore: nativeBatchHasMore,
      turnEpoch: turnEpoch
    )
    return nil
  }

  private func publishActiveWakeDestination(_ primary: PumpTarget?) {
    if let mainLoop {
      commands.wake.setPrimary(MainLoopReasonWakeHandle(sink: mainLoop.wakeSink, reason: .command))
    } else {
      commands.wake.setPrimary(primary?.host.wakeHandle ?? idleWakeHandle)
    }
  }

  private func prepare(_ plan: DesktopLaunchPlan<Output>, token: Attempt) {
    guard case .one(.prepare) = machine.send(.resolved(token)) else { return }
    startup = nil
    self.plan = plan
    do {
      let overrides = SlimAppDevOverrides.resolve()
      let raw = try DesktopWindowLoop.selectWindowDescriptors(from: plan.catalog)
      let descriptors = DesktopWindowLoop.applyHookOverrides(
        plan.hooks, to: DesktopWindowLoop.applyDevOverrides(overrides, to: raw))
      let catalog = DesktopWindowLoop.applyDevThemeOverride(overrides, to: plan.catalog)
      let shell = DesktopShellServicesRuntime(
        commandMenus: catalog.commandMenus,
        useLiveOSDrivers: useLiveOSDrivers, openURLBridge: launchURLBridge ?? MacOpenURLBridge(),
        explicitMetadata: options.appMetadata ?? catalog.appMetadata,
        explicitStorageProvider: options.appStorageProvider,
        credentialStorePolicy: options.credentialStorePolicy, launcherPolicy: options.launcherPolicy
      )
      if let stats = shell.tryHandoffOrInstallOpenURLIngress(wake: { [commands] in
        commands.wake.wake()
      }) {
        report(stats)
        return
      }
      let hosts: [Entry]
      do {
        let rawHosts = try DesktopWindowLoop.openAllHostsOnMainThread(
          descriptors: descriptors, usedIDs: &usedIDs, options: options, hooks: plan.hooks,
          windowFactory: windowFactory)
        hosts = rawHosts.map {
          Entry(
            descriptor: $0.descriptor, windowID: $0.windowID, host: $0.host,
            hostGeneration: allocateHostGeneration())
        }
        do {
          try registerInitialHosts(hosts)
        } catch {
          for entry in hosts.reversed() {
            closeHostSafely(entry.host)
            usedIDs.remove(entry.windowID)
          }
          throw error
        }
      } catch {
        shell.shutdown()
        throw error
      }
      initialHosts = hosts[...]
      let session = DesktopWindowLoop.makeSessionState(
        catalog: catalog, opened: hosts, options: options, hooks: plan.hooks,
        controller: controller, windowFactory: windowFactory,
        accessKitDriverFactory: accessKitDriverFactory,
        sessionClock: clock, activeWakeProxy: commands.wake, shellServices: shell)
      self.session = session
      installApplication(session, hosts: hosts)
      clock.reset()
      let registry = session.channelRegistry
      attachControllerToSessionWake { registry.finishAll() }
    } catch {
      outcome = .failure(error)
    }
  }

  func report(_ stats: DesktopWindowStats) {
    guard let plan else { return }
    commands.launchTask { [commands] in
      let result = await plan.report(stats)
      commands.enqueue { $0.outcome = .success(result) }
    }
  }

  /// Deliver app actions in their session only after native tracking has returned.
  private func deliver(_ handler: () -> Void) {
    MainThreadBridge.$local.withValue(commands, operation: handler)
  }

  private func advance(_ session: Session) {
    let phase = machine.state
    guard phase != .finished, case .none = outcome else { return }
    if case .tearingDown = phase { return }

    if phase.isLive { updateApplication(session) }
    let stopping = failure != nil || DesktopWindowLoop.shouldStopGlobal(session: session)
    if stopping || opening.map({ controller.isCloseRequested(for: $0.windowID) }) == true {
      if let opening, opening.host.windowState.isVisible { opening.host.setVisible(false) }
      startup?.cancel()
    }
    if phase.isLive && !stopping {
      DesktopWindowLoop.pumpDaemonSources(slots: activeSlots, session: session, deliver: deliver)
    }
    if phase.isLive || stopping || phase == .available(.startup) {
      updateSlots(session, closingAll: stopping)
    }
    guard case .available(let mode) = phase else { return }
    if stopping {
      beginTeardown(session)
    } else if !closing.isEmpty {
      if mode == .active && canExitAfterLastClose(session) {
        beginTeardown(session)
      } else {
        beginDrain(session)
      }
    } else if mode == .startup {
      if let entry = initialHosts.popFirst() {
        if initialHosts.isEmpty { initialHosts = [] }
        open(entry, session: session)
      } else {
        startServices(session)
      }
    } else {
      handleReopen(session)
      processRequests(session)
      if canExitAfterLastClose(session) {
        beginTeardown(session)
      }
    }
  }

  func canExitAfterLastClose(_ session: Session) -> Bool {
    activeSlots.isEmpty && opening == nil && !session.daemon.keepsRunning
      && !session.openWindowQueue.hasPending && openRequests.isEmpty
      && !session.daemon.panelQueue.hasPending && panelRequests.isEmpty
  }

  private func startServices(_ session: Session) {
    let daemon = session.daemon
    daemon.installMenuBarExtras(
      activeWakeProxy: commands.wake, controller: controller, hasSettings: session.hasSettings,
      deliver: deliver)
    if !daemon.menuBarExtras.isEmpty && !daemon.trayCenter.hasInstalledItems,
      !activeSlots.contains(where: { $0.context.host.windowState.isVisible })
    {
      failure = DesktopAppError.invalidConfiguration("No system tray item could be installed")
      beginTeardown(session)
      return
    }
    application?.setAccessory(daemon.isDaemonMode)
    guard !canExitAfterLastClose(session) else {
      beginTeardown(session)
      return
    }
    guard case .one(.startServices(let token)) = machine.send(.startServices) else { return }
    let handles = activeSlots.map { $0.context.makeHandle() }
    startup = commands.launchTask { [commands, controller] in
      do {
        try await session.hooks.onBeforeEventLoopStart?(handles, controller)
        commands.enqueue { $0.startWorkers(session, token: token) }
      } catch {
        commands.enqueue { loop in
          guard case .one(.ready) = loop.machine.send(.started(token)) else { return }
          loop.startup = nil
          if !(error is CancellationError && loop.controller.isStopRequested) {
            loop.failure = error
          }
        }
      }
    }
  }

  private func startWorkers(_ session: Session, token: Attempt) {
    guard case .one(.ready) = machine.send(.started(token)) else { return }
    startup = nil
    guard !DesktopWindowLoop.shouldStopGlobal(session: session) else { return }
    updateSlots(session, closingAll: false)
    guard !activeSlots.isEmpty || session.daemon.keepsRunning else { return }
    for index in activeSlots.indices {
      activate(&activeSlots[index], session: session)
    }
    callback = MainThreadBridge.$local.withValue(commands) {
      DesktopWindowLoop.launchReadyCallbackIfNeeded(
        slots: activeSlots, controller: controller,
        onPrimaryHostReady: session.hooks.onPrimaryHostReady,
        onWindowsReady: plan?.onWindowsReady, callbackErrorBox: session.callbackErrorBox)
    }
  }
}

extension DesktopLifecycle {
  func updateSlots(_ session: Session, closingAll: Bool) {
    // Publish a Settings dismissal before testing panel ownership so every child
    // is detached and drained in the same transaction, ahead of its owner.
    for slot in activeSlots where slot.context.descriptor.isSettings {
      let context = slot.context
      if context.shellControls.takeSettingsEscape(), !context.host.hasAttachedSheet {
        context.shellControls.markCloseRequested(suppressWake: true)
      }
    }
    cancelOwnedPanels(session, closingAll: closingAll)
    for index in activeSlots.indices.reversed() {
      let context = activeSlots[index].context
      if closingAll || context.shouldStop
        || (activeSlots[index].workersTask == nil
          && context.host.windowState.hasPendingCloseRequest)
      {
        detach(activeSlots.remove(at: index), session: session)
      } else {
        applyWindowCommands(context, session: session)
        let snapshot = activeSlots[index].applyPendingShellUpdates()
        activeSlots[index].forwardPendingReconfigureIfNeeded(snapshot: snapshot)
      }
    }
  }

  func detach(_ slot: DesktopWindowSlot, session: Session, newest: Bool = false) {
    let context = slot.context
    stagedEvents[context.windowID] = nil
    context.appState.windowBridge.close()
    context.appState.appHost.cancelAllLifecycleTasks()
    if case .child = context.descriptor.ownership { context.host.setParentWindow(nil) }
    if context.descriptor.isOverlayPanel {
      session.daemon.panelQueue.setVisibility(false, for: context.descriptor.id)
    }
    context.host.setLiveResizeHandler(nil)
    context.host.setVisible(false)
    session.channelRegistry.unregister(windowID: context.windowID)
    context.appChannel.finish()
    context.renderChannel.finish()
    slot.workersTask?.cancel()
    // A cancelled opening can reply after all its older siblings have been detached.
    if newest {
      closing.insert(slot, at: 0)
    } else {
      closing.append(slot)
    }
  }

  /// Closing windows leave routing immediately. IDs, native adapters and hosts remain
  /// reserved until the render lane acknowledges surface detach.
  func beginDrain(_ session: Session) {
    guard case .one(.drain(let token)) = machine.send(.drain) else { return }
    swap(&closing, &draining)
    drainWindows {
      guard case .one(.finalize) = $0.machine.send(.drained(token)) else { return }
      $0.finalize(session)
    }
  }

  func beginTeardown(_ session: Session) {
    guard case .one(.teardown(let token)) = machine.send(.stop) else { return }
    session.callbackErrorBox.markTeardownStarted()
    session.workerErrorBox.markTeardownStarted()
    session.openWindowQueue.close()
    session.daemon.shutdown()
    controller.detach()
    callback?.cancel()
    updateSlots(session, closingAll: true)
    for entry in initialHosts { entry.host.setVisible(false) }
    swap(&closing, &draining)
    drainWindows(afterExit: session.hooks.onAfterEventLoopExit, callback: callback) {
      guard case .one(.finish) = $0.machine.send(.stopped(token)) else { return }
      $0.finalize(session)
      if let error = $0.failure ?? session.workerErrorBox.take() ?? session.callbackErrorBox.take()
      {
        $0.outcome = .failure(error)
      } else {
        $0.report(session.statsStore.makeStats())
      }
    }
  }

  private func drainWindows(
    afterExit: (@Sendable () async -> Void)? = nil, callback: Task<Void, Never>? = nil,
    complete: @escaping DesktopThreadCommands<Output>.Command
  ) {
    let workers = draining.compactMap(\.workersTask)
    let states = draining.map(\.context.appState)
    commands.launchTask { [commands] in
      // A cancelled callback may need service shutdown to return.
      await afterExit?()
      await callback?.value
      for worker in workers { await worker.value }
      for state in states { await state.clearWakeAndDetachSurface() }
      commands.enqueue(complete)
    }
  }

  private func finalize(_ session: Session) {
    for slot in draining {
      slot.context.displayLinkPacer.invalidate()
      slot.context.nativeSurfaceReconciler.destroyAll()
      slot.context.a11yBridge?.teardown(recording: session.statsStore)
    }
    if machine.state == .finished {
      for entry in initialHosts.reversed() { closeHostSafely(entry.host) }
      initialHosts = []
    }
    for slot in draining {
      let context = slot.context
      if slot.isTextInputActive { context.host.stopTextInput() }
      closeHostSafely(context.host)
      controller.clearCloseRequest(for: context.windowID)
      usedIDs.remove(context.windowID)
    }
    draining.removeAll()
  }
}
