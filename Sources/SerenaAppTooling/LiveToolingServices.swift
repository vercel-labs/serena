internal import Logging
private import SerenaCore
internal import SerenaDesktop
private import SerenaFileWatching
internal import SerenaInspector
private import SerenaRuntime
internal import SerenaUI
internal import ServiceLifecycle
private import Synchronization
package import UnixSignals

/// Cross-platform graceful shutdown signal defaults for `ServiceGroup`.
package enum ToolingLifecycleSignals {
  package static var gracefulShutdown: [UnixSignal] {
    #if os(Windows) || os(WASI)
      []
    #else
      [.sigint, .sigterm]
    #endif
  }
}

/// Reloads hot tokens on coalesced file events and suppresses repeat attempts for a bad edit.
internal final class HotTokenWatcherService: Service, Sendable {
  private let tokenPath: String
  private let configuredLogger: Logger?
  private let applyOnce: @Sendable () async throws -> Void

  init(
    tokenPath: String,
    logger: Logger? = nil,
    applyOnce: @escaping @Sendable () async throws -> Void
  ) {
    self.tokenPath = tokenPath
    self.configuredLogger = logger
    self.applyOnce = applyOnce
  }

  func run() async throws {
    var logger = configuredLogger ?? Logger.current
    logger[metadataKey: "serena.component"] = "hot-tokens"
    logger[metadataKey: "token_path"] = .string(tokenPath)
    await withLogger(logger) { scoped in
      await cancelWhenGracefulShutdown { [self] in
        let watcher = NativeFileWatcher(roots: [tokenPath])
        defer { watcher.stop() }
        await withTaskCancellationHandler {
          // Reconcile once after registration to cover edits since the launch-time load.
          var lastAttempted = POSIXFileIO.fileStat(at: tokenPath)
          guard await reload(logger: scoped) else { return }
          for await _ in watcher.events {
            guard !Task.isCancelled else { return }
            let current = POSIXFileIO.fileStat(at: tokenPath)
            guard current != lastAttempted else { continue }
            lastAttempted = current
            if current != nil, !(await reload(logger: scoped)) { return }
          }
        } onCancel: {
          watcher.requestStop()
        }
      }
    }
  }

  private func reload(logger: Logger) async -> Bool {
    guard !Task.isCancelled else { return false }
    do {
      try await applyOnce()
    } catch is CancellationError {
      return false
    } catch {
      logger.warning("Hot token reload failed", error: error)
    }
    return true
  }
}

/// Manages live `InspectorServer` and `HotTokenWatcherService` lifecycles attached to
/// `DesktopWindowLoop` via `DesktopLoopHooks`.
internal final class LiveToolingServicesBox: Sendable {
  private struct State: Sendable {
    var primaryServer: InspectorServer?
    var serviceGroup: ServiceGroup?
    var groupTask: Task<Void, Never>?
  }

  private let storage = Mutex(State())

  func start<Root: View>(
    handles: [DesktopWindowHandle],
    controller: DesktopAppController,
    plan: SerenaAppRunner.PreparedLaunch<Root>,
    knobs: InspectorKnobStore,
    logger: Logger,
    hasInspectorCallback: Bool
  ) async throws {
    guard let primary = handles.first else { return }
    let args = plan.args
    var servers: [InspectorServer] = []
    if args.inspectorSocketPath != nil || args.inspectorTCPPort != nil {
      let sceneController = await Self.makeAnyViewSceneController(
        host: primary.appHost,
        plan: plan
      )
      let adapter = await Self.makeAdapter(
        host: primary.appHost,
        knobs: knobs,
        sceneController: sceneController
      )
      if let socketPath = args.inspectorSocketPath {
        servers.append(
          InspectorServer(
            transport: .unixDomainSocket(path: socketPath),
            target: adapter,
            logger: logger
          )
        )
      }
      if let tcpPort = args.inspectorTCPPort {
        servers.append(
          InspectorServer(
            transport: .loopbackTCP(host: args.inspectorTCPHost ?? "127.0.0.1", port: tcpPort),
            target: adapter,
            logger: logger
          )
        )
      }
    }

    var services: [any Service] = servers
    if let loader = plan.tokenLoader {
      let watcher = await Self.makeAnyViewTokenWatcher(
        loader: loader,
        host: primary.appHost,
        baseTheme: plan.baseTheme,
        logger: logger
      )
      services.append(watcher)
    }

    guard !services.isEmpty else { return }
    let signals = hasInspectorCallback ? [] : ToolingLifecycleSignals.gracefulShutdown
    let group = ServiceGroup(services: services, gracefulShutdownSignals: signals)
    // The group spans the start and shutdown hooks; shutdown awaits this owned task.
    let groupTask = Task(priority: .utility) {
      do {
        try await group.run()
      } catch {
        logger.warning("Live tooling service group exited with error", error: error)
      }
      if !hasInspectorCallback {
        controller.requestStop()
      }
    }
    storage.withLock { state in
      state.primaryServer = servers.first
      state.serviceGroup = group
      state.groupTask = groupTask
    }
    do {
      for server in servers {
        _ = try await server.waitUntilListening()
      }
    } catch {
      await shutdown()
      throw error
    }
  }

  func invokeInspectorReady(
    _ callback: @Sendable (InspectorServer, ServiceGroup) async throws -> Void
  ) async throws {
    let pair: (InspectorServer, ServiceGroup)? = storage.withLock { state in
      guard let server = state.primaryServer, let group = state.serviceGroup else { return nil }
      return (server, group)
    }
    guard let (server, group) = pair else { return }
    try await callback(server, group)
  }

  func shutdown() async {
    let (group, task): (ServiceGroup?, Task<Void, Never>?) = storage.withLock { state in
      let out = (state.serviceGroup, state.groupTask)
      state.primaryServer = nil
      state.serviceGroup = nil
      state.groupTask = nil
      return out
    }
    if let group {
      await group.triggerGracefulShutdown()
    }
    if let task {
      await task.value
    }
  }

  @AppActor
  private static func makeAdapter(
    host: SerenaAppHost<AnyView>,
    knobs: InspectorKnobStore,
    sceneController: InspectorSceneController
  ) -> AppHostInspectorAdapter<AnyView> {
    AppHostInspectorAdapter(host: host, knobs: knobs, sceneController: sceneController)
  }

  @AppActor
  private static func makeAnyViewSceneController<Root: View>(
    host: SerenaAppHost<AnyView>,
    plan: SerenaAppRunner.PreparedLaunch<Root>
  ) -> InspectorSceneController {
    let erasedScenes = plan.allScenes.map { entry in
      AppSceneEntry<AnyView>(
        name: entry.name,
        description: entry.description,
        provenance: entry.provenance,
        defaultTitle: entry.defaultTitle,
        defaultWidth: entry.defaultWidth,
        defaultHeight: entry.defaultHeight,
        defaultTheme: entry.defaultTheme,
        presentMode: entry.presentMode,
        applyEnvironment: entry.applyEnvironment,
        makeRoot: { AnyView(entry.makeRoot()) }
      )
    }
    let switcher = RunnerSceneSwitcher(
      host: host,
      scenes: erasedScenes,
      activeName: plan.selected.name,
      args: plan.args
    )
    return InspectorSceneController(
      listScenes: { switcher.listScenes() },
      switchScene: { id in switcher.switchScene(id: id) }
    )
  }

  @AppActor
  private static func makeAnyViewTokenWatcher(
    loader: TokenPatchLoader,
    host: SerenaAppHost<AnyView>,
    baseTheme: Theme,
    logger: Logger
  ) -> HotTokenWatcherService {
    SerenaAppRunner.makeTokenWatcher(
      loader: loader,
      host: host,
      baseTheme: baseTheme,
      logger: logger
    )
  }
}

@UIActor
internal final class RunnerSceneSwitcher<Root: View> {
  private let host: SerenaAppHost<Root>
  private let scenes: [AppSceneEntry<Root>]
  private let args: CLIArgs
  private var activeName: String

  init(
    host: SerenaAppHost<Root>,
    scenes: [AppSceneEntry<Root>],
    activeName: String,
    args: CLIArgs
  ) {
    self.host = host
    self.scenes = scenes
    self.activeName = activeName
    self.args = args
  }

  func listScenes() -> [InspectorSceneSummary] {
    scenes.map { entry in
      InspectorSceneSummary(
        id: entry.name,
        title: entry.defaultTitle ?? entry.name,
        description: entry.description,
        isActive: entry.name == activeName
      )
    }
  }

  func switchScene(id: String) -> Bool {
    guard let entry = scenes.first(where: { $0.name == id }) else { return false }
    activeName = entry.name
    if !args.hasExplicitTheme, let theme = entry.defaultTheme {
      host.setTheme(theme)
    }
    if let applyEnv = entry.applyEnvironment {
      host.applySceneEnvironment(applyEnv)
    }
    host.root = entry.makeRoot()
    return true
  }
}
