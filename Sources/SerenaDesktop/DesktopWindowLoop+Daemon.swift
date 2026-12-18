internal import SerenaCore
internal import SerenaDesktopServices
internal import SerenaHost
package import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

/// Single-consumer wake gate for Thread 0 while a daemon has no open windows.
/// A wake before the wait stays pending; multiple wakes coalesce into one pump pass.
internal final class DaemonWakeGate: WindowWakeHandle {
  private let gate = OSConditionLock()
  private let signalled = Atomic(false)

  func wake() {
    gate.withLock {
      signalled.store(true, ordering: .relaxed)
      gate.signal()
    }
  }

  func wait(timeoutMilliseconds: Int32) {
    gate.withLock {
      gate.wait(timeoutMilliseconds: timeoutMilliseconds) {
        !signalled.load(ordering: .relaxed)
      }
      signalled.store(false, ordering: .relaxed)
    }
  }
}

/// Thread-safe FIFO queue bridging `PanelController` / `TogglePanelAction` calls to OS Thread 0.
internal final class DesktopPanelQueue: Sendable {
  private struct Storage: Sendable {
    var pending: [PanelControlRequest] = []
    var visibilityByID: [String: Bool] = [:]
    var isClosed: Bool = false
  }

  private let storage = Mutex(Storage())
  private let wakeHandle: any WindowWakeHandle

  init(wakeHandle: any WindowWakeHandle) {
    self.wakeHandle = wakeHandle
  }

  var hasPending: Bool {
    storage.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  func setVisibility(_ visible: Bool, for id: String) {
    storage.withLock { $0.visibilityByID[id] = visible }
  }

  func isVisible(id: String) -> Bool {
    storage.withLock { $0.visibilityByID[id] ?? false }
  }

  func enqueue(_ request: PanelControlRequest) {
    let shouldWake = storage.withLock { current -> Bool in
      guard !current.isClosed else { return false }
      current.pending.append(request)
      return true
    }
    if shouldWake {
      wakeHandle.wake()
    }
  }

  func drain() -> [PanelControlRequest] {
    storage.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [PanelControlRequest] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  func close() {
    storage.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
    }
  }
}

/// Wake handle signaling macOS's main `CFRunLoop` from any thread when running a windowless
/// Cocoa daemon with 0 open windows.
internal struct MacCocoaDaemonWakeHandle: WindowWakeHandle, Sendable {
  func wake() {
    DesktopAppRunLoop.wakeAppRunLoop()
  }
}

/// Session-scoped daemon, system-tray, global-shortcut, and panel-controller
/// services attached to `DesktopWindowLoop.SessionState`.
internal final class DesktopDaemonRuntime: Sendable {
  let runsAsDaemon: Bool
  var isDaemonMode: Bool {
    runsAsDaemon && (menuBarExtras.isEmpty || trayCenter.hasInstalledItems)
  }
  let useMacCocoaRunLoop: Bool
  let menuBarExtras: [MenuBarExtraDescriptor]
  let trayCenter: SystemTrayCenter
  let shortcutCenter: GlobalShortcutCenter
  let panelQueue: DesktopPanelQueue
  let panelController: PanelController
  let togglePanelAction: TogglePanelAction
  let shellServices: DesktopShellServicesRuntime
  let announcements: AccessibilityAnnouncement.Mailbox?
  private let keepAlive: Bool
  var keepsRunning: Bool { isDaemonMode || keepAlive }
  let applicationRequests: DesktopApplicationRequests

  init(
    catalog: SceneCatalog,
    activeWakeProxy: ActiveWakeProxy,
    options: DesktopLaunchOptions,
    hasCustomWindowFactory: Bool = false,
    existingShellServices: DesktopShellServicesRuntime? = nil
  ) {
    self.runsAsDaemon = catalog.runsAsDaemon
    self.keepAlive = catalog.keepAliveWhenAllWindowsClosed && !catalog.isDaemonMode
    self.applicationRequests = DesktopApplicationRequests(wake: activeWakeProxy)
    self.announcements =
      options.enableAccessibility && !hasCustomWindowFactory
      ? AccessibilityAnnouncement.Mailbox { activeWakeProxy.wake() } : nil
    let useLiveOS =
      options.videoDriverOverride == nil && !hasCustomWindowFactory
      && options.trayDriverFactory == nil && options.shortcutDriverFactory == nil
    #if os(macOS)
      self.useMacCocoaRunLoop = catalog.runsAsDaemon && useLiveOS
    #else
      self.useMacCocoaRunLoop = false
    #endif
    self.menuBarExtras = catalog.menuBarExtras
    self.shellServices =
      existingShellServices
      ?? DesktopShellServicesRuntime(
        commandMenus: catalog.commandMenus,
        useLiveOSDrivers: useLiveOS,
        explicitMetadata: options.appMetadata ?? catalog.appMetadata,
        explicitStorageProvider: options.appStorageProvider,
        credentialStorePolicy: options.credentialStorePolicy, launcherPolicy: options.launcherPolicy
      )
    let trayDriver = options.trayDriverFactory?() ?? DesktopOSDrivers.makeSystemTray()
    let shortcutDriver =
      options.shortcutDriverFactory?() ?? DesktopOSDrivers.makeGlobalShortcut()
    self.trayCenter = SystemTrayCenter(driver: trayDriver)
    self.shortcutCenter = GlobalShortcutCenter(driver: shortcutDriver)
    self.shortcutCenter.enableThread0Marshalling(true)
    let pQueue = DesktopPanelQueue(wakeHandle: activeWakeProxy)
    self.panelQueue = pQueue
    self.panelController = PanelController(
      dispatch: { pQueue.enqueue($0) },
      queryVisible: { pQueue.isVisible(id: $0) }
    )
    self.togglePanelAction = TogglePanelAction { id in
      pQueue.enqueue(.toggle(id: id))
    }
    shortcutCenter.setWakeHandler { activeWakeProxy.wake() }
    options.onShortcutCenterReady?(shortcutCenter)
  }

  func installMenuBarExtras(
    activeWakeProxy: ActiveWakeProxy,
    controller: DesktopAppController,
    hasSettings: Bool = false,
    deliver: (() -> Void) -> Void = { $0() }
  ) {
    let pQueue = panelQueue
    var failedInstallCount = 0
    for extra in menuBarExtras {
      let spec = extra.makeTrayItemSpec()
      let panelID = extra.panelID
      let onClick = extra.onClick
      let onMenu = extra.onMenuItemSelected
      let installed = trayCenter.install(
        spec: spec,
        wake: { activeWakeProxy.wake() },
        handler: { event in
          switch event {
          case .clicked:
            if let panelID {
              pQueue.enqueue(.toggle(id: panelID))
            }
            onClick?()
          case .menuItemSelected(_, let menuItemID):
            if let onMenu {
              onMenu(menuItemID)
            } else if menuItemID == "quit" {
              controller.requestStop()
            } else if let panelID {
              switch menuItemID {
              case "open", "open-\(panelID)": pQueue.enqueue(.show(id: panelID))
              case "toggle", "toggle-\(panelID)": pQueue.enqueue(.toggle(id: panelID))
              default: break
              }
            }
          }
        }
      )
      if !installed { failedInstallCount += 1 }
    }
    if failedInstallCount > 0 {
      SerenaLogging.logWarning(
        component: "desktop",
        "System tray driver could not install requested menu bar items",
        metadata: ["failedCount": String(failedInstallCount)]
      )
    }
    shellServices.installDeclaredCommands(hasSettings: hasSettings) { activeWakeProxy.wake() }
    _ = shortcutCenter.pollEvents(now: 0.0, deliver: deliver)
  }

  func shutdown() {
    panelQueue.close()
    shellServices.shutdown()
    trayCenter.shutdown()
    shortcutCenter.shutdown()
  }
}

extension DesktopWindowLoop {
  /// Drains tray clicks, global shortcuts, deep links, and `PanelController` commands on Thread 0.
  internal static func pumpDaemonSources(
    slots: [DesktopWindowSlot],
    session: SessionState,
    deliver: (() -> Void) -> Void
  ) {
    let daemon = session.daemon
    _ = daemon.trayCenter.pollEvents(deliver: deliver)
    _ = daemon.shortcutCenter.pollEvents(now: session.elapsedSeconds(), deliver: deliver)
    daemon.shellServices.pollEvents(deliver: deliver)
    daemon.shellServices.menus.pump(slots: slots, deliver: deliver) { session.openSettings() }
    if let mailbox = daemon.announcements {
      for item in mailbox.drain() {
        Self.postAnnouncement(item, slots: slots)
      }
    }
    if !slots.isEmpty {
      let incomingURLs = daemon.shellServices.drainPendingOpenURLs()
      if !incomingURLs.isEmpty {
        let targetIndex =
          slots.firstIndex(where: { $0.context.host.windowState.isFocused })
          ?? slots.firstIndex(where: {
            $0.context.host.windowState.isOpen && !$0.context.descriptor.isOverlayPanel
          })
          ?? 0
        slots[targetIndex].context.appChannel.pushEvents(incomingURLs.map { .openURL($0) })
      }
    }
  }

  internal static func processPanelRequest(
    _ request: PanelControlRequest, slots: [DesktopWindowSlot], session: SessionState
  ) -> String? {
    switch request {
    case .show(let id):
      return Self.setPanelVisible(true, id: id, slots: slots, session: session)
    case .hide(let id):
      return Self.setPanelVisible(false, id: id, slots: slots, session: session)
    case .toggle(let id):
      return Self.setPanelVisible(
        !session.daemon.panelQueue.isVisible(id: id), id: id, slots: slots, session: session)
    case .setFrame(let id, let frame):
      if let slot = Self.findPanelSlot(id: id, in: slots) {
        slot.context.host.setFrame(frame)
        let ws = slot.context.host.windowState
        _ = slot.context.shellControls.updateWindowGeometry(ws)
        if slot.context.usedHardwareSurface && !ws.isSurfacePaused {
          slot.context.renderChannel.requestResizeAndPresent(
            width: ws.pixelWidth, height: ws.pixelHeight, clearReconfigureRetry: true
          )
        }
      }
    case .setAlpha(let id, let alpha, let animated):
      Self.findPanelSlot(id: id, in: slots)?.context.host.setOverlayAlpha(alpha, animated: animated)
    case .setInputRegions(let id, let regions):
      if let slot = Self.findPanelSlot(id: id, in: slots) {
        slot.context.host.setInputRegions(regions)
      }
    }
    return nil
  }

  internal static func shouldStopGlobal(session: SessionState) -> Bool {
    if session.controller.isStopRequested { return true }
    if let maxFrames = session.options.maxFrames, session.statsStore.framesPresented >= maxFrames {
      return true
    }
    if let maxDuration = session.options.maxDurationSeconds,
      session.elapsedSeconds() >= maxDuration
    {
      return true
    }
    return false
  }

  private static func findPanelSlot(
    id: String,
    in slots: [DesktopWindowSlot]
  ) -> DesktopWindowSlot? {
    slots.first { $0.context.descriptor.id == id || $0.context.windowID == id }
  }

  internal static func setPanelVisible(
    _ visible: Bool,
    id: String,
    slots: [DesktopWindowSlot],
    session: SessionState
  ) -> String? {
    if let existing = Self.findPanelSlot(id: id, in: slots) {
      if case .child(let owner) = existing.context.descriptor.ownership {
        let parent = slots.first { $0.context.windowID == owner && !$0.context.shouldStop }
        guard !visible || parent != nil else { return nil }
        existing.context.host.setParentWindow(visible ? parent?.context.host : nil)
      }
      existing.context.host.setVisible(visible)
      existing.context.syncVisibility(session.daemon.panelQueue)
      return nil
    }
    return visible ? id : nil
  }
}
