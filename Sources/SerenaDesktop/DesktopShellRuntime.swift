internal import SerenaCore
internal import SerenaDesktopServices
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

/// Session-scoped native desktop shell services injected into `DesktopWindowLoop` scenes.
internal final class DesktopShellServicesRuntime: Sendable {
  private struct OpenURLState: Sendable {
    var pendingURLs: [String] = []
    var handoffServer: SingleInstanceHandoffServer?
    var isClosed: Bool = false
  }

  let useLiveOSDrivers: Bool
  let fileDialogs: FileDialogCenter
  let menus: DesktopMenus
  let notifications: OSNotificationCenter
  let desktopServices: OSDesktopServices
  let credentialStore: any SecureCredentialStore
  let feedback: DesktopFeedback
  let appMetadata: AppMetadata
  let appStorageProvider: any AppStorageProvider
  private let openURLBridge: MacOpenURLBridge
  private let openURLState = Mutex(OpenURLState())

  init(
    commandMenus: [CommandMenu],
    useLiveOSDrivers: Bool,
    openURLBridge: MacOpenURLBridge = MacOpenURLBridge(),
    explicitMetadata: AppMetadata? = nil,
    explicitStorageProvider: (any AppStorageProvider)? = nil,
    credentialStorePolicy: CredentialStorePolicy = .init(),
    launcherPolicy: DesktopLauncherPolicy = .init()
  ) {
    self.useLiveOSDrivers = useLiveOSDrivers
    self.openURLBridge = openURLBridge
    let resolvedMetadata = AppMetadata.resolveDefault(explicit: explicitMetadata)
    self.appMetadata = resolvedMetadata
    let driver: any NativeMenuDriver =
      useLiveOSDrivers ? DesktopOSDrivers.makeNativeMenu() : MockNativeMenuDriver()
    self.menus = DesktopMenus(
      center: NativeMenuCenter(driver: driver), name: resolvedMetadata.displayName,
      commands: commandMenus)
    self.feedback = DesktopFeedback(live: useLiveOSDrivers, identifier: resolvedMetadata.identifier)
    if let explicitStorageProvider {
      self.appStorageProvider = explicitStorageProvider
    } else if useLiveOSDrivers {
      self.appStorageProvider = FileAppStorageProvider(metadata: resolvedMetadata)
    } else {
      self.appStorageProvider = MemoryAppStorageProvider()
    }
    if useLiveOSDrivers {
      self.fileDialogs = FileDialogCenter(driver: DesktopOSDrivers.makeFileDialog())
      self.notifications = OSNotificationCenter(driver: DesktopOSDrivers.makeNotifications())
      self.desktopServices = OSDesktopServices(
        driver: DesktopOSDrivers.makeLauncher(policy: launcherPolicy),
        policy: launcherPolicy
      )
      self.credentialStore = SecureCredentialStoreFactory.makeDefault(policy: credentialStorePolicy)
    } else {
      self.fileDialogs = FileDialogCenter(driver: MockFileDialogDriver())
      self.notifications = OSNotificationCenter(driver: MockOSNotificationDriver())
      self.desktopServices = OSDesktopServices(
        driver: MockDesktopLauncherDriver(), policy: launcherPolicy
      )
      self.credentialStore = InMemoryCredentialStore()
    }
  }

  var hasPendingOpenURLs: Bool {
    openURLState.withLock { !$0.isClosed && !$0.pendingURLs.isEmpty }
  }

  /// Resolves live `argv` URL handoff or installs macOS `kAEGetURL` ingress and single-instance
  /// handoff server before SDL event pumping begins. Returns immediate exit stats when handed off.
  func tryHandoffOrInstallOpenURLIngress(
    wake: @escaping @Sendable () -> Void
  ) -> DesktopWindowStats? {
    let schemes = appMetadata.urlSchemes
    var launchURLs: [String] = []
    if useLiveOSDrivers && !schemes.isEmpty {
      launchURLs = OpenURLValidator.parseLaunchURLArguments(
        CommandLine.arguments, allowedSchemes: schemes
      )
      if !launchURLs.isEmpty,
        SingleInstanceHandoff.tryForwardURLs(
          launchURLs,
          identifier: appMetadata.identifier,
          allowedSchemes: schemes
        )
      {
        shutdown()
        return DesktopWindowStats(
          windowsOpened: 0,
          framesPresented: 0,
          eventsDispatched: 0,
          idleWaits: 0,
          usedHardwareSurface: false,
          videoDriver: "handoff"
        )
      }
    }
    installOpenURLIngress(launchURLs: launchURLs, wake: wake)
    return nil
  }

  /// Installs macOS `kAEGetURL` ingress (before SDL event pumping begins), pre-seeds any validated
  /// launch `argv` URLs, and starts the single-instance handoff server when live OS drivers and
  /// declared `AppMetadata.urlSchemes` are active.
  func installOpenURLIngress(
    launchURLs: [String] = [],
    wake: @escaping @Sendable () -> Void
  ) {
    enqueueIncomingOpenURLs(launchURLs)
    guard useLiveOSDrivers else { return }
    if !openURLBridge.isInstalled { openURLBridge.install(wake: wake) }
    guard !appMetadata.urlSchemes.isEmpty else { return }
    let server = SingleInstanceHandoff.startServer(
      identifier: appMetadata.identifier,
      allowedSchemes: appMetadata.urlSchemes,
      onURLs: { [weak self] urls in
        self?.enqueueIncomingOpenURLs(urls)
      },
      wake: wake
    )
    let previous = openURLState.withLock { state -> SingleInstanceHandoffServer? in
      guard !state.isClosed else { return server }
      let old = state.handoffServer
      state.handoffServer = server
      return old
    }
    previous?.stop()
  }

  func enqueueIncomingOpenURLs(_ urls: [String]) {
    guard !urls.isEmpty else { return }
    let allowedSchemes = appMetadata.urlSchemes
    var validated: [String] = []
    validated.reserveCapacity(urls.count)
    for url in urls {
      if let safe = OpenURLValidator.validate(url, allowedSchemes: allowedSchemes) {
        validated.append(safe)
      }
    }
    guard !validated.isEmpty else { return }
    openURLState.withLock { state in
      guard !state.isClosed else { return }
      let remaining = max(OpenURLValidator.maxLaunchURLCount - state.pendingURLs.count, 0)
      guard remaining > 0 else { return }
      state.pendingURLs.append(contentsOf: validated.prefix(remaining))
    }
  }

  func drainPendingOpenURLs() -> [String] {
    let bridged = openURLBridge.pollAll()
    if !bridged.isEmpty {
      enqueueIncomingOpenURLs(bridged)
    }
    return openURLState.withLock { state in
      guard !state.isClosed, !state.pendingURLs.isEmpty else { return [] }
      var drained: [String] = []
      swap(&drained, &state.pendingURLs)
      return drained
    }
  }

  func installDeclaredCommands(hasSettings: Bool, wake: @escaping @Sendable () -> Void) {
    feedback.install(wake: wake)
    notifications.setWakeHandler(wake)
    menus.install(hasSettings: hasSettings, wake: wake)
  }

  func apply(to env: inout EnvironmentValues) {
    feedback.apply(to: &env)
    env.fileDialogs = fileDialogs
    env.nativeMenus = menus.center
    env.notifications = notifications
    env.desktopServices = desktopServices
    env.credentialStore = credentialStore
    env.isHeadlessSession = !useLiveOSDrivers
    env.appMetadata = appMetadata
    env.appStorageProvider = appStorageProvider
  }

  func pollEvents(deliver: (() -> Void) -> Void = { $0() }) {
    feedback.pollEvents()
    _ = notifications.pollResponses(deliver: deliver)
    let bridged = openURLBridge.pollAll()
    if !bridged.isEmpty {
      enqueueIncomingOpenURLs(bridged)
    }
  }

  func shutdown() {
    let server = openURLState.withLock { state -> SingleInstanceHandoffServer? in
      state.isClosed = true
      state.pendingURLs.removeAll(keepingCapacity: false)
      let active = state.handoffServer
      state.handoffServer = nil
      return active
    }
    server?.stop()
    openURLBridge.uninstall()
    try? appStorageProvider.flush()
    feedback.shutdown()
    menus.shutdown()
    notifications.shutdown()
  }
}
