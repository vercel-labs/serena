private import Logging
private import SerenaCore
private import SerenaFileWatching
private import SerenaInspector
internal import ServiceLifecycle
internal import Synchronization

#if canImport(Subprocess)
  internal import Subprocess
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if os(Windows)
  private import WinSDK
#elseif !os(WASI)
  internal import SystemPackage
  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #elseif canImport(Android)
    private import Android
  #endif
#endif

/// Workspace-local `.serena/dev-session.json` descriptor written by `DevRunner` while active.
package struct DevSessionMetadata: Codable, Sendable, Equatable {
  package var socketPath: String
  package var tcpHost: String?
  package var tcpPort: Int?
  package var product: String
  package var appName: String
  package var packagePath: String
  package var pid: Int32
  package var status: String
  package var lastBuildStatus: String
  package var logPath: String
  package var startedAtUnixSeconds: Int64
  package var updatedAt: Int64

  package init(
    socketPath: String,
    product: String,
    packagePath: String,
    pid: Int32,
    startedAtUnixSeconds: Int64? = nil,
    tcpHost: String? = nil,
    tcpPort: Int? = nil,
    appName: String? = nil,
    status: String = "starting",
    lastBuildStatus: String = "pending",
    logPath: String? = nil,
    updatedAt: Int64? = nil
  ) {
    let started = startedAtUnixSeconds ?? Int64(Date().timeIntervalSince1970)
    self.socketPath = socketPath
    self.tcpHost = tcpHost
    self.tcpPort = tcpPort
    self.product = product
    self.appName = appName ?? product
    self.packagePath = packagePath
    self.pid = pid
    self.status = status
    self.lastBuildStatus = lastBuildStatus
    self.logPath = logPath ?? DevRunner.devLogFilePath(forPackagePath: packagePath)
    self.startedAtUnixSeconds = started
    self.updatedAt = updatedAt ?? started
  }

  package init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let socket = try container.decodeIfPresent(String.self, forKey: .socketPath) ?? ""
    let tcpHost = try container.decodeIfPresent(String.self, forKey: .tcpHost)
    let tcpPort = try container.decodeIfPresent(Int.self, forKey: .tcpPort)
    let product = try container.decodeIfPresent(String.self, forKey: .product) ?? ""
    let appName = try container.decodeIfPresent(String.self, forKey: .appName) ?? product
    let packagePath = try container.decodeIfPresent(String.self, forKey: .packagePath) ?? "."
    let pid = try container.decodeIfPresent(Int32.self, forKey: .pid) ?? 0
    let started =
      try container.decodeIfPresent(Int64.self, forKey: .startedAtUnixSeconds)
      ?? Int64(Date().timeIntervalSince1970)
    let updated = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? started
    let status = try container.decodeIfPresent(String.self, forKey: .status) ?? "running"
    let lastBuild =
      try container.decodeIfPresent(String.self, forKey: .lastBuildStatus) ?? "unknown"
    let logPath =
      try container.decodeIfPresent(String.self, forKey: .logPath)
      ?? DevRunner.devLogFilePath(forPackagePath: packagePath)

    self.socketPath = socket
    self.tcpHost = tcpHost
    self.tcpPort = tcpPort
    self.product = product
    self.appName = appName
    self.packagePath = packagePath
    self.pid = pid
    self.status = status
    self.lastBuildStatus = lastBuild
    self.logPath = logPath
    self.startedAtUnixSeconds = started
    self.updatedAt = updated
  }
}

extension DevOptions {
  /// Validates configured identifiers, paths, traits, loopback TCP endpoint, and poll interval.
  package func validate() throws(PackageError) {
    if let product { try PackageOptions.validateSafeName(product, field: "product name") }
    try PackageOptions.validateFilePath(packagePath, field: "package")
    guard !watchPaths.isEmpty else {
      throw .invalidConfiguration("At least one --watch path is required")
    }
    for path in watchPaths { try PackageOptions.validateFilePath(path, field: "watch") }
    if let tokensPath { try PackageOptions.validateFilePath(tokensPath, field: "tokens") }
    for trait in traits { try PackageOptions.validateTraitName(trait) }
    try PackageOptions.validateFilePath(inspectorSocketPath, field: "inspector socket")
    if let tcpHost = inspectorTCPHost, !InspectorServer.isLoopbackHost(tcpHost) {
      throw .invalidConfiguration(
        "Non-loopback --inspector-tcp host '\(tcpHost)' is rejected; use 127.0.0.1, localhost, "
          + "or ::1"
      )
    }
    if let tcpPort = inspectorTCPPort, tcpPort < 0 || tcpPort > 65_535 {
      throw .invalidConfiguration("Invalid --inspector-tcp port '\(tcpPort)'; expected 0...65535")
    }
  }
}

extension DevRunner {
  /// Returns `<packagePath>/.serena`, the workspace-local state directory used by `serena dev`.
  package static func serenaStateDirectory(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(packagePath, ".serena")
  }

  /// Returns `<packagePath>/.serena/dev-session.json`.
  package static func devSessionFilePath(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(
      Self.serenaStateDirectory(forPackagePath: packagePath),
      "dev-session.json"
    )
  }

  /// Writes `session` atomically to `<packagePath>/.serena/dev-session.json`, creating `.serena/`
  /// when needed, and returns the written file path.
  @discardableResult
  package static func writeDevSession(
    _ session: DevSessionMetadata,
    inPackagePath packagePath: String
  ) throws(PackageError) -> String {
    let stateDir = Self.serenaStateDirectory(forPackagePath: packagePath)
    try PackageFileSystem.createDirectory(at: stateDir)
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(session)
    } catch {
      throw .fileOperationFailed(
        operation: "encode-dev-session",
        path: sessionPath,
        reason: String(describing: error)
      )
    }
    var bytes = Array(data)
    bytes.append(0x0A)
    try PackageFileSystem.writeBytes(bytes, to: sessionPath)
    return sessionPath
  }

  /// Maximum permitted byte size for `.serena/dev-session.json` (1 MiB).
  package static let maxDevSessionBytes: Int = 1_048_576

  /// Reads `<packagePath>/.serena/dev-session.json` safely via a bounded non-blocking fd read,
  /// rejecting symlinks, FIFOs, and oversized files; returns `nil` when absent.
  package static func readDevSession(
    inPackagePath packagePath: String
  ) throws(PackageError) -> DevSessionMetadata? {
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    let bytes: [UInt8]
    do {
      bytes = try BoundedFileIO.readAll(
        at: sessionPath,
        maxBytes: Self.maxDevSessionBytes,
        noFollow: true
      )
    } catch BoundedFileReadError.notFound {
      return nil
    } catch BoundedFileReadError.notRegularFile {
      throw .invalidPath(
        field: "dev-session",
        path: sessionPath,
        reason: "dev-session.json must be a regular file (symlinks and FIFOs are rejected)"
      )
    } catch BoundedFileReadError.fileTooLarge(let limit, _) {
      throw .manifestParseFailed(reason: "dev-session.json exceeds \(limit) byte limit")
    } catch {
      throw .fileOperationFailed(
        operation: "read",
        path: sessionPath,
        reason: error.description
      )
    }
    do {
      return try JSONDecoder().decode(DevSessionMetadata.self, from: Data(bytes))
    } catch {
      throw .manifestParseFailed(reason: "invalid dev-session.json: \(error)")
    }
  }

  /// Removes `<packagePath>/.serena/dev-session.json` if it exists.
  package static func removeDevSession(inPackagePath packagePath: String) {
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    if PackageFileSystem.isRegularFile(at: sessionPath) {
      try? PackageFileSystem.removeItemIfExists(at: sessionPath)
    }
  }

  /// Builds the `swift build` and `--show-bin-path` argument arrays for `serena dev`.
  internal static func debugBuildArguments(
    packagePath: String,
    productName: String,
    traits: [String],
    disableDefaultTraits: Bool
  ) -> (buildArgs: [String], showPathArgs: [String]) {
    let traitArgs = PackageOptions.swiftBuildTraitArguments(
      traits: traits,
      disableDefaultTraits: disableDefaultTraits
    )
    var buildArgs = ["build", "--package-path", packagePath]
    buildArgs.append(contentsOf: traitArgs)
    buildArgs.append(contentsOf: ["--product", productName])

    var showPathArgs = ["build", "--package-path", packagePath]
    showPathArgs.append(contentsOf: traitArgs)
    showPathArgs.append("--show-bin-path")
    return (buildArgs, showPathArgs)
  }

  #if canImport(Subprocess)
    internal static func childEnvironment(
      inspectorSocketPath: String,
      inspectorTCPHost: String?,
      inspectorTCPPort: Int?
    ) -> Environment {
      var updates: [Environment.Key: String?] = [
        Environment.Key(stringLiteral: "SERENA_INSPECTOR_SOCK"): inspectorSocketPath
      ]
      if let tcpPort = inspectorTCPPort {
        let endpoint = InspectorServer.formatLoopbackEndpoint(
          host: inspectorTCPHost ?? "127.0.0.1",
          port: tcpPort
        )
        updates[Environment.Key(stringLiteral: "SERENA_INSPECTOR_TCP")] = endpoint
      }
      return Environment.inherit.updating(updates)
    }

    internal static func makeGracefulPlatformOptions() -> PlatformOptions {
      var platform = PlatformOptions()
      platform.teardownSequence = [
        .gracefulShutDown(allowedDurationToNextStep: .seconds(3))
      ]
      return platform
    }

    internal static func exitCode(from status: TerminationStatus) -> Int32 {
      switch status {
      case .exited(let code):
        return Int32(truncatingIfNeeded: code)
      #if !os(Windows)
        case .signaled(let signal):
          return 128 + Int32(truncatingIfNeeded: signal)
      #endif
      }
    }
  #endif

  /// Watches `roots` using either `NativeFileWatcher` (`.native`) or timed scanning (`.poll`),
  /// classifying `tokens.json` updates in place and returning the snapshot on `.swift` edits.
  internal static func waitForSwiftEdit(
    roots: [String],
    baseDirectory: String,
    watchMode: DevWatchMode = .native,
    pollIntervalMs: Int = NativeFileWatcher.defaultPollIntervalMs,
    debounceMs: Int = NativeFileWatcher.defaultDebounceMs,
    baseline: SourceTreeSnapshot,
    onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)? = nil
  ) async -> SourceTreeSnapshot? {
    switch watchMode {
    case .native:
      return await Self.waitForSwiftEditNative(
        roots: roots,
        baseDirectory: baseDirectory,
        pollIntervalMs: pollIntervalMs,
        debounceMs: debounceMs,
        baseline: baseline,
        onTokensChanged: onTokensChanged
      )
    case .poll:
      return await Self.waitForSwiftEditPolling(
        roots: roots,
        baseDirectory: baseDirectory,
        pollIntervalMs: pollIntervalMs,
        baseline: baseline,
        onTokensChanged: onTokensChanged
      )
    }
  }

  private static func waitForSwiftEditNative(
    roots: [String],
    baseDirectory: String,
    pollIntervalMs: Int,
    debounceMs: Int,
    baseline: SourceTreeSnapshot,
    onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)?
  ) async -> SourceTreeSnapshot? {
    var current = baseline
    let watcher = NativeFileWatcher(
      roots: roots,
      baseDirectory: baseDirectory,
      debounceMs: debounceMs,
      ignoredDirectories: SourceTreeSnapshot.ignoredDirectories,
      fallbackPollIntervalMs: pollIntervalMs
    )
    defer { watcher.stop() }

    if let immediate = await Self.scanAndClassifyChanges(
      roots: roots,
      baseDirectory: baseDirectory,
      current: &current,
      onTokensChanged: onTokensChanged
    ) {
      return immediate
    }

    return await withTaskCancellationHandler {
      for await _ in watcher.events {
        if Task.isCancelled { return nil }
        if let updated = await Self.scanAndClassifyChanges(
          roots: roots,
          baseDirectory: baseDirectory,
          current: &current,
          onTokensChanged: onTokensChanged
        ) {
          return updated
        }
      }
      return nil
    } onCancel: {
      watcher.requestStop()
    }
  }

  private static func waitForSwiftEditPolling(
    roots: [String],
    baseDirectory: String,
    pollIntervalMs: Int,
    baseline: SourceTreeSnapshot,
    onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)?
  ) async -> SourceTreeSnapshot? {
    var current = baseline
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: .milliseconds(pollIntervalMs))
      } catch {
        return nil
      }
      if let updated = await Self.scanAndClassifyChanges(
        roots: roots,
        baseDirectory: baseDirectory,
        current: &current,
        onTokensChanged: onTokensChanged
      ) {
        return updated
      }
    }
    return nil
  }

  private static func scanAndClassifyChanges(
    roots: [String],
    baseDirectory: String,
    current: inout SourceTreeSnapshot,
    onTokensChanged: (@Sendable (SourceTreeSnapshot) -> Void)?
  ) async -> SourceTreeSnapshot? {
    guard !Task.isCancelled else { return nil }
    let scanned = await SourceTreeSnapshot.captureAsync(roots: roots, baseDirectory: baseDirectory)
    guard !Task.isCancelled else { return nil }
    let delta = SourceTreeSnapshot.diff(from: current, to: scanned)
    if delta.requiresRebuild {
      Logger.current.info(
        "Detected Swift file edits; restarting",
        metadata: ["changed_files": "\(delta.swiftFilesChanged.count)"]
      )
      return scanned
    }
    if delta.tokenFileChanged {
      current = scanned
      onTokensChanged?(scanned)
      Logger.current.info("Theme tokens updated; hot-reloading in place")
    }
    return nil
  }
}

extension AppPackager {
  /// Detects the sole executable product in `packagePath` via `swift package dump-package`.
  package static func detectSingleExecutableProduct(
    in packagePath: String
  ) async throws(PackageError) -> String {
    let dump = try await PackageCommandRunner.run(
      "swift",
      arguments: ["package", "--package-path", packagePath, "dump-package"]
    )
    let executables = try Self.parseExecutableProducts(fromDumpPackageJSON: dump.stdout)
    if executables.isEmpty {
      throw .noExecutableProduct(packagePath: packagePath)
    }
    if executables.count > 1 {
      throw .ambiguousExecutableProducts(products: executables)
    }
    let detected = executables[0]
    try PackageOptions.validateSafeName(detected, field: "product name")
    return detected
  }
}

extension PackageFileSystem {
  /// Removes a stale Unix domain socket file at `path` without touching regular files or dirs.
  internal static func removeSocketIfPresent(at path: String) {
    guard POSIXFileIO.isValidPath(path) else { return }
    POSIXSocketSupport.unlinkIfSocket(path: path)
  }
}

/// `ServiceLifecycle.Service` driving the `serena dev` incremental build, launch, and hot-reload
/// loop with cooperative graceful shutdown cancellation.
internal final class DevRunnerService: Service, Sendable {
  private let options: DevOptions
  private let exitCodeStorage = Mutex<Int32>(0)

  internal init(options: DevOptions) {
    self.options = options
  }

  internal var exitCode: Int32 {
    exitCodeStorage.withLock { $0 }
  }

  internal func run() async throws {
    let options = self.options
    try await cancelWhenGracefulShutdown { [self] in
      do {
        let code = try await DevRunner.executeSession(options: options)
        self.exitCodeStorage.withLock { $0 = code }
      } catch is CancellationError {
        self.exitCodeStorage.withLock { $0 = 0 }
      } catch let error as PackageError where Task.isCancelled {
        Logger.current.debug("Dev runner stopped during shutdown", error: error)
        self.exitCodeStorage.withLock { $0 = 0 }
      }
    }
  }
}

/// Cross-platform zero-copy child stdout/stderr passthrough writer for `DevRunner`.
@safe
internal enum DevStreamIO {
  #if canImport(Subprocess)
    internal static func writeStdout(_ chunk: SubprocessOutputSequence.Buffer) {
      #if os(Windows)
        Self.writeWindowsSpan(chunk.bytes, stdHandle: STD_OUTPUT_HANDLE)
      #else
        Self.writeSpan(chunk.bytes, to: .standardOutput)
      #endif
    }

    internal static func writeStderr(_ chunk: SubprocessOutputSequence.Buffer) {
      #if os(Windows)
        Self.writeWindowsSpan(chunk.bytes, stdHandle: STD_ERROR_HANDLE)
      #else
        Self.writeSpan(chunk.bytes, to: .standardError)
      #endif
    }
  #endif

  #if !os(Windows) && !os(WASI)
    /// A broken output pipe must not stop either child stream or change signal disposition.
    internal static func writeSpan(_ span: RawSpan, to fd: FileDescriptor) {
      guard span.byteCount > 0 else { return }
      #if canImport(Darwin)
        guard DevPipeProtection.begin(fd.rawValue) else { return }
        defer { DevPipeProtection.end() }
      #else
        // Linux directs SIGPIPE to the writer thread. Keep this region synchronous.
        var set = sigset_t()
        var previous = sigset_t()
        unsafe sigemptyset(&set)
        unsafe sigaddset(&set, SIGPIPE)
        guard unsafe pthread_sigmask(SIG_BLOCK, &set, &previous) == 0 else { return }
        defer { _ = unsafe pthread_sigmask(SIG_SETMASK, &previous, nil) }
        var pending = sigset_t()
        guard unsafe sigpending(&pending) == 0 else { return }
        let alreadyPending = unsafe sigismember(&pending, SIGPIPE) == 1
      #endif
      do {
        try span.withUnsafeBytes { raw in
          _ = try unsafe fd.writeAll(raw)
        }
      } catch {
        #if !canImport(Darwin)
          // Drain only a newly queued signal; an ignored SIGPIPE may not queue one at all.
          guard error as? Errno == .brokenPipe, !alreadyPending else { return }
          var timeout = timespec()
          while unsafe sigtimedwait(&set, nil, &timeout) == -1 && errno == EINTR {}
        #endif
      }
    }
  #elseif os(Windows)
    private static func writeWindowsSpan(_ span: RawSpan, stdHandle: DWORD) {
      let byteCount = span.byteCount
      guard byteCount > 0 else { return }
      let rawHandle = unsafe GetStdHandle(stdHandle)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else { return }
      span.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < byteCount {
          var stepWritten: DWORD = 0
          let remaining = byteCount - offset
          let ptr = unsafe base.advanced(by: offset)
          let ok = unsafe WriteFile(handle, ptr, DWORD(remaining), &stepWritten, nil)
          guard ok && stepWritten > 0 else { break }
          offset += Int(stepWritten)
        }
      }
    }
  #endif
}
