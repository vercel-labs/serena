package import Logging
private import SerenaCore
private import SerenaInspector

#if canImport(Subprocess)
  internal import ServiceLifecycle
  private import Subprocess
  #if canImport(System)
    private import System
  #else
    private import SystemPackage
  #endif
#endif

/// Live incremental build-and-restart development runner powering `serena dev`.
package struct DevRunner: Sendable {
  private enum CycleOutcome: Sendable {
    case child(Result<Int32, PackageError>)
    case edit(SourceTreeSnapshot?)
  }

  package init() {}

  /// Builds a human-readable execution plan for `serena dev --dry-run`.
  package static func plan(_ options: DevOptions) throws(PackageError) -> [String] {
    try options.validate()
    let productLabel =
      options.product
      ?? "<auto-detect single executable product in '\(options.packagePath)'>"
    let resolvedTokens = Self.resolveTokensPath(for: options)
    let launchArgs = Self.childLaunchArguments(options: options, resolvedTokensPath: resolvedTokens)
    let argText = launchArgs.joined(separator: " ")
    let watchList = options.watchPaths.joined(separator: ", ")
    let (buildArgs, _) = Self.debugBuildArguments(
      packagePath: options.packagePath,
      productName: productLabel,
      traits: options.traits,
      disableDefaultTraits: options.disableDefaultTraits
    )
    let sessionPath = Self.devSessionFilePath(forPackagePath: options.packagePath)

    var steps: [String] = [
      "Resolve executable product: \(productLabel)",
      "Build debug product: swift \(buildArgs.joined(separator: " "))",
      "Launch child process: <bin>/\(productLabel) \(argText)",
    ]
    if options.once {
      steps.append("Run single launch cycle (--once) and propagate child exit code")
    } else if options.watchMode == .native {
      steps.append(
        "Watch [\(watchList)] via native OS watcher (fallback poll \(options.pollIntervalMs)ms; "
          + "live JSON tokens hot-reload in place; .swift edits rebuild and restart via SIGTERM)"
      )
    } else {
      steps.append(
        "Watch [\(watchList)] every \(options.pollIntervalMs)ms "
          + "(live JSON tokens hot-reload in place; .swift edits rebuild and restart via SIGTERM)"
      )
    }
    steps.append(
      "Remove inspector socket '\(options.inspectorSocketPath)' and session file "
        + "'\(sessionPath)' on exit"
    )
    return steps
  }

  /// Builds CLI arguments forwarded to the launched Serena application binary.
  package static func childLaunchArguments(
    options: DevOptions,
    resolvedTokensPath: String?
  ) -> [String] {
    var args: [String] = []
    if !options.passThroughArguments.contains("--headless") {
      args.append("--window")
    }
    args.append(contentsOf: ["--inspector-sock", options.inspectorSocketPath])
    if let tcpPort = options.inspectorTCPPort {
      let endpoint = InspectorServer.formatLoopbackEndpoint(
        host: options.inspectorTCPHost ?? "127.0.0.1",
        port: tcpPort
      )
      args.append(contentsOf: ["--inspector-tcp", endpoint])
    }
    if let resolvedTokensPath {
      args.append(contentsOf: ["--hot-tokens", resolvedTokensPath])
    }
    args.append(contentsOf: options.passThroughArguments)
    return args
  }

  /// Executes the live build, launch, and hot-reload loop inside `ServiceGroup` until exit or
  /// graceful shutdown signal.
  package static func run(
    _ options: DevOptions,
    logger: Logger? = nil
  ) async throws(PackageError) -> Int32 {
    try options.validate()
    if options.dryRun {
      return 0
    }

    #if canImport(Subprocess)
      let runGroup: @Sendable () async throws(PackageError) -> Int32 = {
        let service = DevRunnerService(options: options)
        let serviceGroup = ServiceGroup(
          services: [service],
          gracefulShutdownSignals: LifecycleSignals.gracefulShutdown
        )
        do {
          try await serviceGroup.run()
        } catch let error as PackageError {
          throw error
        } catch is CancellationError {
          return 0
        } catch {
          throw .commandFailed(
            command: options.product ?? "serena-dev",
            status: "dev-loop-error",
            stderr: String(describing: error)
          )
        }
        return service.exitCode
      }

      let baseMetadata: Logger.Metadata =
        options.product.map { ["product": "\($0)"] } ?? [:]
      if var explicit = logger {
        explicit[metadataKey: "serena.component"] = "dev"
        for (key, value) in baseMetadata {
          explicit[metadataKey: key] = value
        }
        return try await withLogger(explicit) { _ async throws(PackageError) in
          try await runGroup()
        }
      }
      return try await SerenaLogging.withComponent("dev", metadata: baseMetadata) {
        _ async throws(PackageError) in
        try await runGroup()
      }
    #else
      throw .commandFailed(
        command: "serena dev", status: "unsupported",
        stderr: "Subprocess is unavailable on this platform"
      )
    #endif
  }
}

extension DevRunner {
  internal typealias Build = @Sendable (DevOptions, String) async throws(PackageError) -> String

  internal static func executeSession(
    options: DevOptions,
    build: @escaping Build = { options, productName async throws(PackageError) in
      try await DevRunner.buildDebugProduct(
        packagePath: options.packagePath,
        productName: productName,
        traits: options.traits,
        disableDefaultTraits: options.disableDefaultTraits
      )
    },
    onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)? = nil
  ) async throws(PackageError) -> Int32 {
    let productName: String
    if let explicit = options.product {
      productName = explicit
    } else {
      productName = try await AppPackager.detectSingleExecutableProduct(in: options.packagePath)
    }

    return try await withLogger(
      mergingMetadata: [
        "product": "\(productName)",
        "inspector_socket": "\(options.inspectorSocketPath)",
      ]
    ) { logger async throws(PackageError) in
      let resolvedTokens = Self.resolveTokensPath(for: options)
      let launchArgs = Self.childLaunchArguments(
        options: options,
        resolvedTokensPath: resolvedTokens
      )
      let watchRoots = Self.effectiveWatchRoots(
        options: options,
        resolvedTokensPath: resolvedTokens
      )

      let socketParent = PackageFileSystem.parentDirectory(of: options.inspectorSocketPath)
      try PackageFileSystem.createDirectory(at: socketParent)
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)

      let normalizedPackage = DevOptions.normalizedPackagePath(options.packagePath)
      let session = DevSessionMetadata(
        socketPath: options.inspectorSocketPath,
        product: productName,
        packagePath: normalizedPackage,
        pid: CoreAtomicFileIO.currentProcessID(),
        tcpHost: options.inspectorTCPHost,
        tcpPort: options.inspectorTCPPort,
        appName: productName,
        status: DevSessionStatus.building.rawValue,
        lastBuildStatus: DevBuildStatus.building.rawValue
      )
      _ = try Self.writeDevSession(session, inPackagePath: options.packagePath)
      Self.appendDevLogLine(
        "Starting dev session for \(productName) (sock=\(options.inspectorSocketPath))",
        source: "dev",
        inPackagePath: options.packagePath
      )
      logger.info("Inspector socket configured")
      return try await Session(
        options: options, product: productName, launchArgs: launchArgs,
        watchRoots: watchRoots, onTokensChanged: onTokensChanged, build: build
      ).run()
    }
  }

  private struct Session {
    let options: DevOptions
    let product: String
    let launchArgs: [String]
    let watchRoots: [String]
    let onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)?
    let build: Build

    func run() async throws(PackageError) -> Int32 {
      var machine = StateMachineRunner<DevLoopMachine>(initialState: .idle)
      var snapshot = SourceTreeSnapshot()
      var event: DevLoopMachine.Event = Task.isCancelled ? .shutdownRequested : .start
      // Each effect completes before the next transition. Cancellation never skips teardown.
      while true {
        guard case .one(let effect) = machine.send(event) else {
          preconditionFailure("Unexpected dev loop event: \(event)")
        }
        switch effect {
        case .build(let attempt, let kind):
          if kind == .initial && !options.once {
            snapshot = await SourceTreeSnapshot.captureAsync(
              roots: watchRoots, baseDirectory: options.packagePath
            )
          }
          event = await performBuild(attempt, kind: kind)
        case .launchChild(let attempt, let binary):
          event = await launch(
            attempt, binary: binary, machine: &machine, snapshot: &snapshot
          )
        case .stopChild:
          preconditionFailure("Child stop requires a live launch scope")
        case .waitForNextEdit(let attempt):
          if let next = await DevRunner.waitForSwiftEdit(
            roots: watchRoots, baseDirectory: options.packagePath, watchMode: options.watchMode,
            pollIntervalMs: options.pollIntervalMs, baseline: snapshot,
            onTokensChanged: onTokensChanged
          ) {
            snapshot = next
            event = .sourceChanged(attempt)
          } else {
            event = .shutdownRequested
          }
        case .teardown(let attempt):
          update(.stopping)
          PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
          DevRunner.removeDevSession(inPackagePath: options.packagePath)
          event = .teardownCompleted(attempt)
          continue
        case .finish(let result):
          return try result.get()
        }
        if Task.isCancelled { event = .shutdownRequested }
      }
    }

    private func update(_ status: DevSessionStatus, _ build: DevBuildStatus? = nil) {
      DevRunner.updateSessionState(
        inPackagePath: options.packagePath, status: status.rawValue,
        lastBuildStatus: build?.rawValue
      )
    }

    private func performBuild(_ attempt: Attempt, kind: DevLoopMachine.BuildKind) async
      -> DevLoopMachine.Event
    {
      guard !Task.isCancelled else { return .shutdownRequested }
      let label = kind == .initial ? "Build" : "Rebuild"
      if kind == .rebuild {
        update(.rebuilding, .building)
        DevRunner.appendDevLogLine(
          "Rebuilding \(product)", source: "build", inPackagePath: options.packagePath
        )
        Logger.current.info("Rebuilding product")
      }
      do {
        let binary = try await build(options, product)
        guard !Task.isCancelled else { return .shutdownRequested }
        update(.running, .succeeded)
        DevRunner.appendDevLogLine(
          "\(label) succeeded: \(binary)", source: "build", inPackagePath: options.packagePath
        )
        return .buildSucceeded(attempt, binary: binary)
      } catch {
        guard !Task.isCancelled else { return .shutdownRequested }
        update(.buildFailed, .failed)
        DevRunner.appendDevLogLine(
          "\(label) failed: \(error)", source: "build", inPackagePath: options.packagePath
        )
        if kind == .rebuild {
          Logger.current.error("Build failed; waiting for next Swift edit", error: error)
        }
        return .buildFailed(attempt, error)
      }
    }

    private func launch(
      _ attempt: Attempt, binary: String,
      machine: inout StateMachineRunner<DevLoopMachine>, snapshot: inout SourceTreeSnapshot
    ) async -> DevLoopMachine.Event {
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
      let baseline = snapshot
      return await withTaskGroup(of: CycleOutcome.self) { group in
        group.addTask { .child(await runChild(binary)) }
        if !options.once {
          group.addTask {
            let next = await DevRunner.waitForSwiftEdit(
              roots: watchRoots, baseDirectory: options.packagePath, watchMode: options.watchMode,
              pollIntervalMs: options.pollIntervalMs, baseline: baseline,
              onTokensChanged: onTokensChanged
            )
            return .edit(next)
          }
        }
        switch await group.next() {
        case .child(let outcome):
          group.cancelAll()
          switch outcome {
          case .success(let code): return .childExited(attempt, code)
          case .failure(let error): return .launchFailed(attempt, error)
          }
        case .edit(.some(let next)):
          snapshot = next
          guard case .one(.stopChild(let stop)) = machine.send(.sourceChanged(attempt)) else {
            preconditionFailure("Unexpected edit outside a live child")
          }
          // Subprocess.run performs graceful teardown on cancellation. Join before rebuilding.
          group.cancelAll()
          await group.waitForAll()
          return .childStopped(stop)
        case .edit(nil), nil:
          group.cancelAll()
          return .shutdownRequested
        }
      }
    }

    private func runChild(_ binary: String) async -> Result<Int32, PackageError> {
      #if canImport(Subprocess)
        let environment = DevRunner.childEnvironment(
          inspectorSocketPath: options.inspectorSocketPath,
          inspectorTCPHost: options.inspectorTCPHost,
          inspectorTCPPort: options.inspectorTCPPort
        )
        do {
          try Task.checkCancellation()
          if options.once {
            let result = try await Subprocess.run(
              .path(FilePath(binary)), arguments: Arguments(launchArgs), environment: environment,
              workingDirectory: FilePath(options.packagePath),
              platformOptions: DevRunner.makeGracefulPlatformOptions(),
              input: .none, output: .currentStandardOutput, error: .currentStandardError
            )
            return .success(DevRunner.exitCode(from: result.terminationStatus))
          }
          let result = try await Subprocess.run(
            .path(FilePath(binary)), arguments: Arguments(launchArgs), environment: environment,
            workingDirectory: FilePath(options.packagePath),
            platformOptions: DevRunner.makeGracefulPlatformOptions(),
            input: .none, output: .sequence, error: .sequence
          ) { execution in
            await DevRunner.forwardChildOutput(execution, packagePath: options.packagePath)
          }
          return .success(DevRunner.exitCode(from: result.terminationStatus))
        } catch {
          return .failure(
            .commandFailed(
              command: binary, status: "launch-error", stderr: String(describing: error))
          )
        }
      #else
        return .failure(
          .commandFailed(
            command: binary, status: "unsupported",
            stderr: "Subprocess is unavailable on this platform")
        )
      #endif
    }
  }

  #if canImport(Subprocess)
    private static func forwardChildOutput(
      _ execution: Execution<NoInput, SequenceOutput, SequenceOutput>,
      packagePath: String
    ) async {
      let log = DevLogBatch(packagePath: packagePath)
      await log.withPeriodicFlush {
        await withDiscardingTaskGroup { group in
          group.addTask {
            do {
              for try await chunk in execution.standardOutput {
                DevStreamIO.writeStdout(chunk)
                log.append(chunk.bytes)
              }
            } catch {}
          }
          group.addTask {
            do {
              for try await chunk in execution.standardError {
                DevStreamIO.writeStderr(chunk)
                log.append(chunk.bytes)
              }
            } catch {}
          }
        }
      }
    }
  #endif
}
