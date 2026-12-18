import ArgumentParser
import Logging
import SerenaAppTooling
import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaInspector
import SerenaRuntime
import SerenaTesting
import SerenaUI
import ServiceLifecycle
import Synchronization
import Testing

@testable import SerenaCLIKit

#if canImport(Subprocess)
  import Subprocess
  #if canImport(System)
    import System
  #else
    import SystemPackage
  #endif
#endif

private struct CapturedToolingLog: Sendable, Equatable {
  let level: Logger.Level
  let message: String
  let metadata: Logger.Metadata
}

private final class ToolingLogBuffer: Sendable {
  private let storage = Mutex<[CapturedToolingLog]>([])

  func append(_ entry: CapturedToolingLog) {
    storage.withLock { $0.append(entry) }
  }

  var entries: [CapturedToolingLog] {
    storage.withLock { $0 }
  }
}

private struct CapturingToolingLogHandler: LogHandler {
  var logLevel: Logger.Level = .trace
  var metadata: Logger.Metadata = [:]
  var metadataProvider: Logger.MetadataProvider?
  let buffer: ToolingLogBuffer

  subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }

  func log(event: LogEvent) {
    var merged = metadata
    if let provided = metadataProvider?.get() {
      merged.merge(provided) { _, new in new }
    }
    if let eventMetadata = event.metadata {
      merged.merge(eventMetadata) { _, new in new }
    }
    buffer.append(
      CapturedToolingLog(
        level: event.level,
        message: event.message.description,
        metadata: merged
      )
    )
  }
}

private struct TestRootCLI: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena",
    version: SerenaCLIInfo.version,
    subcommands: [
      TestPackageSub.self,
      TestInitSub.self,
      TestDevSub.self,
      TestMCPSub.self,
    ],
    defaultSubcommand: TestPackageSub.self
  )

  @OptionGroup
  var global: SerenaGlobalOptions
}

private struct TestPackageSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "package")
  @OptionGroup var global: SerenaGlobalOptions
  @OptionGroup var options: PackageCLIOptions
}

private struct TestInitSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "init")
  @OptionGroup var global: SerenaGlobalOptions
  @OptionGroup var options: InitCLIOptions
}

private struct TestDevSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "dev")
  @OptionGroup var global: SerenaGlobalOptions
  @OptionGroup var options: DevCLIOptions
}

private struct TestMCPSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "mcp")
  @OptionGroup var global: SerenaGlobalOptions
  @OptionGroup var options: MCPCLIOptions
}

private final class TrackingMCPTransport: MCPInspectorTransport {
  private let callCountBox = Mutex(0)
  private let closeCountBox = Mutex(0)

  var callCount: Int { callCountBox.withLock { $0 } }
  var closeCount: Int { closeCountBox.withLock { $0 } }

  func call(method: String, params: JSONValue?) async throws -> JSONValue {
    callCountBox.withLock { $0 += 1 }
    return .object(["method": .string(method)])
  }

  func close() async {
    closeCountBox.withLock { $0 += 1 }
  }
}

private actor DedicatedWindowThreadRunner {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func runSync<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
    try work()
  }
}

@Suite("ArgumentParser OptionGroups, SerenaConfiguration & Unified ServiceGroup", .serialized)
struct SerenaCLIAndLifecycleTests {
  @Test("CLIArgs parses launch flags, --log-level, --help, and launches SerenaAppRunner")
  func cliArgsParsingLogLevelAndRunner() async throws {
    let args = try CLIArgs.parse([
      "--scene", "diff-review",
      "--size", "1024x768",
      "--scale", "2",
      "--theme", "dark",
      "--log-level", "debug",
      "--settle",
      "--headless",
    ])
    #expect(args.scene == "diff-review")
    #expect(args.width == 1024)
    #expect(args.height == 768)
    #expect(args.scale == 2.0)
    #expect(args.colorScheme == .dark)
    #expect(args.logLevel == .debug)
    #expect(args.settle)
    #expect(args.forceHeadless)

    let validLevels: [(String, Logger.Level)] = [
      ("trace", .trace),
      ("debug", .debug),
      ("info", .info),
      ("notice", .notice),
      ("warning", .warning),
      ("warn", .warning),
      ("error", .error),
      ("critical", .critical),
    ]
    for (raw, expected) in validLevels {
      let levelArgs = try CLIArgs.parse(["--log-level", raw])
      #expect(levelArgs.logLevel == expected)
    }

    #expect(throws: CLIArgsError.invalidLogLevel("loud")) {
      _ = try CLIArgs.parse(["--log-level", "loud"])
    }
    #expect(throws: CLIArgsError.missingValue(flag: "--log-level")) {
      _ = try CLIArgs.parse(["--log-level="])
    }
    #expect(throws: CLIArgsError.emptyValue(flag: "--log-level")) {
      _ = try CLIArgs.parse(["--log-level", ""])
    }

    let helpArgs = try CLIArgs.parse(["--help"])
    #expect(helpArgs.showHelp)
    let shortHelp = try CLIArgs.parse(["-h"])
    #expect(shortHelp.showHelp)

    let scenes = [
      AppSceneEntry(name: "diff-review", description: "Diff view") {
        Text("Diff Review Fixture").id("diff-review-label")
      }
    ]
    let helpResult = try await SerenaAppRunner.run(
      appName: "serena-studio-demo",
      description: "Demo Studio App",
      scenes: scenes,
      args: helpArgs
    )
    #expect(helpResult.exitCode == 0)
    #expect(helpResult.standardOutput.contains("Demo Studio App"))
    #expect(helpResult.standardOutput.contains("Usage: serena-studio-demo"))

    let runResult = try await SerenaAppRunner.run(
      appName: "serena-studio-demo",
      description: "Demo Studio App",
      scenes: scenes,
      args: args
    )
    #expect(runResult.exitCode == 0)
    #expect(runResult.sceneName == "diff-review")
  }

  @Test("SERENA_HEADLESS & SERENA_INSPECTOR_SOCK resolve via SerenaConfiguration with warnings")
  func configurationEnvironmentVariablesAndWarnings() throws {
    for truthy in ["1", "true", "TRUE", " yes "] {
      SerenaConfiguration.withValues(["SERENA_HEADLESS": truthy]) {
        #expect(CLIArgs.isSerenaHeadlessEnvSet)
      }
    }
    for falsy in ["0", "false", "no", ""] {
      let buffer = ToolingLogBuffer()
      let logger = Logger(label: "test.headless") { _ in
        CapturingToolingLogHandler(buffer: buffer)
      }
      withLogger(logger) { _ in
        SerenaConfiguration.withValues(["SERENA_HEADLESS": falsy]) {
          #expect(!CLIArgs.isSerenaHeadlessEnvSet)
        }
      }
      #expect(buffer.entries.isEmpty)
    }

    let warningBuffer = ToolingLogBuffer()
    let warningLogger = Logger(label: "test.headless.warn") { _ in
      CapturingToolingLogHandler(buffer: warningBuffer)
    }
    withLogger(warningLogger) { _ in
      SerenaConfiguration.withValues(["SERENA_HEADLESS": "maybe"]) {
        #expect(!CLIArgs.isSerenaHeadlessEnvSet)
      }
    }
    #expect(warningBuffer.entries.count == 1)
    #expect(warningBuffer.entries[0].level == .warning)
    #expect(warningBuffer.entries[0].metadata["serena.component"] == "tooling")
    #expect(warningBuffer.entries[0].metadata["value"] == "maybe")

    try SerenaConfiguration.withValues(["SERENA_INSPECTOR_SOCK": "/tmp/config-mcp.sock"]) {
      let opts = try MCPOptions.parse([])
      #expect(opts.socketPath == "/tmp/config-mcp.sock")
      #expect(!opts.showHelp)
    }
  }

  @Test("ArgumentParser root command routes default package, --version, init, dev passthrough")
  func argumentParserRootRoutingAndGlobalLogLevel() throws {
    // Solo --version exits cleanly with version info.
    do {
      _ = try TestRootCLI.parseAsRoot(["--version"])
      Issue.record("Expected version request CleanExit/ParserError")
    } catch {
      #expect(TestRootCLI.exitCode(for: error).isSuccess)
      #expect(TestRootCLI.message(for: error) == SerenaCLIInfo.version)
    }

    // --format + --version <semver> without subcommand routes to defaultSubcommand (package).
    let pkgDefault = try TestRootCLI.parseAsRoot([
      "--product", "serena-studio",
      "--format", "app",
      "--version", "1.2.0",
    ])
    let pkgCmd = try #require(pkgDefault as? TestPackageSub)
    let pkgOpts = try pkgCmd.options.toPackageOptions()
    #expect(pkgOpts.product == "serena-studio")
    #expect(pkgOpts.format == .app)
    #expect(pkgOpts.version == "1.2.0")

    // init subcommand.
    let initParsed = try TestRootCLI.parseAsRoot([
      "init", "--name", "WinDemo", "--output", "/tmp/win-demo",
    ])
    let initCmd = try #require(initParsed as? TestInitSub)
    let initOpts = try initCmd.options.toInitOptions()
    #expect(initOpts.name == "WinDemo")
    #expect(initOpts.outputDirectory == "/tmp/win-demo")

    // dev subcommand preserves passthrough flags after `--` without leaking to global --log-level.
    let devParsed = try TestRootCLI.parseAsRoot([
      "--log-level", "debug",
      "dev", "--once", "--product", "Demo",
      "--", "--scene", "diff-review", "--log-level", "trace",
    ])
    let devCmd = try #require(devParsed as? TestDevSub)
    #expect(devCmd.global.logLevel == .debug)
    let devOpts = try devCmd.options.toDevOptions()
    #expect(devOpts.once)
    #expect(devOpts.product == "Demo")
    #expect(devOpts.passThroughArguments == ["--scene", "diff-review", "--log-level", "trace"])
  }

  @Test("MCPServerBridge ServiceLifecycle.Service closes transport on ServiceGroup shutdown")
  func mcpBridgeServiceGracefulShutdownClosesTransport() async throws {
    let transport = TrackingMCPTransport()
    let writtenLines = Mutex<[String]>([])
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self)

    let bridge = MCPServerBridge(
      transport: transport,
      makeLineStream: { stream },
      writeLine: { line in
        writtenLines.withLock { $0.append(line) }
      }
    )
    let serviceGroup = ServiceGroup(services: [bridge])
    let groupTask = Task {
      try await serviceGroup.run()
    }

    continuation.yield("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline {
      if writtenLines.withLock({ !$0.isEmpty }) { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let response = try JSONRPCResponse.parse(writtenLines.withLock { $0[0] })
    #expect(response.id == .int(1))
    #expect(response.result == .object([:]))
    #expect(transport.closeCount == 0)

    // Trigger graceful shutdown while stdin stream is still open; bridge must exit and close.
    await serviceGroup.triggerGracefulShutdown()
    try await groupTask.value
    continuation.finish()

    #expect(transport.closeCount == 1)
  }

  @Test("CLI --version and --help parsing emit zero logs even under SERENA_LOG_LEVEL=trace")
  func cliVersionAndHelpEmitZeroLogsInProcess() {
    let buffer = ToolingLogBuffer()
    let logger = Logger(label: "test.cli.purity") { _ in
      CapturingToolingLogHandler(buffer: buffer)
    }
    withLogger(logger) { _ in
      SerenaConfiguration.withValues(["SERENA_LOG_LEVEL": "trace"]) {
        do {
          _ = try TestRootCLI.parseAsRoot(["--version"])
          Issue.record("Expected clean version exit")
        } catch {
          #expect(TestRootCLI.exitCode(for: error).isSuccess)
          #expect(TestRootCLI.message(for: error) == SerenaCLIInfo.version)
        }

        let helpText = TestRootCLI.helpMessage()
        #expect(helpText.contains("SUBCOMMANDS:"))
        #expect(helpText.contains("package (default)"))
        do {
          let helpCommand = try TestRootCLI.parseAsRoot(["--help"])
          #expect(type(of: helpCommand)._commandName == "help")
        } catch {
          #expect(TestRootCLI.exitCode(for: error).isSuccess)
          let rendered = TestRootCLI.fullMessage(for: error)
          #expect(rendered.contains("SUBCOMMANDS:"))
        }
      }
    }
    #expect(buffer.entries.isEmpty)
  }

  #if canImport(Subprocess)
    @Test(
      "serena-cli subprocess emits zero logs to stdout on --version and --help",
      .enabled(if: SerenaCLIAndLifecycleTests.locateSerenaCLIBinary() != nil)
    )
    func serenaCLIStdoutCleanOnVersionAndHelp() async throws {
      let cliPath = try #require(Self.locateSerenaCLIBinary())
      let traceEnv = Environment.inherit.updating([
        Environment.Key(stringLiteral: "SERENA_LOG_LEVEL"): "trace"
      ])

      let versionOut = try await Subprocess.run(
        .path(FilePath(cliPath)),
        arguments: ["--version"],
        environment: traceEnv,
        output: .string(limit: 16_384),
        error: .string(limit: 16_384)
      )
      #expect(versionOut.terminationStatus.isSuccess)
      let versionTrimmed = versionOut.standardOutput.trimmingASCIIWhitespace()
      #expect(versionTrimmed == SerenaCLIInfo.version)
      #expect(versionOut.standardError.isEmpty)

      let helpOut = try await Subprocess.run(
        .path(FilePath(cliPath)),
        arguments: ["--help"],
        environment: traceEnv,
        output: .string(limit: 32_768),
        error: .string(limit: 16_384)
      )
      #expect(helpOut.terminationStatus.isSuccess)
      #expect(helpOut.standardOutput.contains("SUBCOMMANDS:"))
      #expect(helpOut.standardOutput.contains("package (default)"))
      #expect(!helpOut.standardOutput.contains("trace serena"))
      #expect(!helpOut.standardOutput.contains("info serena"))
      #expect(helpOut.standardError.isEmpty)
    }

    private static func locateSerenaCLIBinary() -> String? {
      #if os(Windows)
        let name = "serena-cli.exe"
      #else
        let name = "serena-cli"
      #endif
      for arg in CommandLine.arguments where arg.contains("/") || arg.contains("\\") {
        var dir = PackageFileSystem.parentDirectory(of: arg)
        for _ in 0..<5 {
          let candidate = PackageFileSystem.joinPath(dir, name)
          if POSIXFileIO.isExecutableFile(at: candidate) {
            return candidate
          }
          let parent = PackageFileSystem.parentDirectory(of: dir)
          if parent == dir { break }
          dir = parent
        }
      }
      return nil
    }
  #endif
}
