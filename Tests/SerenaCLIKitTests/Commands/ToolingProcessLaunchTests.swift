#if !os(Windows) && canImport(Subprocess)
  import SerenaCore
  import Subprocess
  import Testing

  #if canImport(System)
    import System
  #else
    import SystemPackage
  #endif

  @testable import SerenaCLIKit

  /// Swift Testing itself runs in a task, so exercise the true synchronous entry point with a
  /// standalone executable. Opt in with SERENA_RUN_LAUNCH_E2E=1 to build a local consumer.
  @Suite("Tooling process entry point")
  struct ToolingProcessLaunchTests {
    @Test(
      "Headless main services MainActor, prints its custom summary and translates exit codes",
      .enabled(if: SerenaConfiguration.trimmedString(forKey: "serena.run.launch.e2e") == "1")
    )
    func terminalEntry() async throws {
      let root = "\(POSIXFileIO.temporaryDirectory)/launch-\(UInt64.random(in: 0...UInt64.max))"
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let repo = (0..<4).reduce(String(describing: #filePath)) { path, _ in
        PackageFileSystem.parentDirectory(of: path)
      }
      try ProjectScaffolder.scaffold(
        InitOptions(name: "LaunchProbe", outputDirectory: root, serenaPath: repo)
      )
      try POSIXFileIO.writeUTF8(Self.source, to: "\(root)/Sources/LaunchProbe/LaunchProbeApp.swift")
      _ = try await PackageCommandRunner.run(
        "swift", arguments: ["build", "-j", "2"], workingDirectory: root
      )
      let binary = Executable.path(FilePath("\(root)/.build/debug/LaunchProbe"))
      let capture = try await Subprocess.run(
        binary, arguments: ["--headless", "--size", "128x64"],
        output: .string(limit: 8192), error: .string(limit: 8192)
      )
      #expect(capture.terminationStatus == .exited(0))
      #expect(capture.standardOutput.trimmingASCIIWhitespace() == "main actor: 128")
      let missing = try await Subprocess.run(
        binary, arguments: ["--headless", "--scene", "absent"],
        output: .discarded, error: .discarded
      )
      #expect(missing.terminationStatus == .exited(64))
      let failed = try await Subprocess.run(
        binary, arguments: ["--headless", "--size", "256x64"],
        output: .discarded, error: .discarded
      )
      #expect(failed.terminationStatus == .exited(1))
    }

    private static let source = #"""
      import Serena
      import SerenaAppTooling
      #if canImport(Darwin)
        import Darwin
      #elseif canImport(Glibc)
        import Glibc
      #else
        import Musl
      #endif

      @main enum Entry {
        static func main() throws {
          _ = alarm(20)
          try Probe.main()
        }
      }

      struct Probe: ToolingApp {
        enum Failure: Error { case expected }
        var message = "sync"

        static func makeHeadlessApp(
          options: EmptyLaunchOptions, context: ToolingLaunchContext
        ) async throws -> Self {
          let width = await MainActor.run { context.args.width }
          if width == 256 { throw Failure.expected }
          var app = Self()
          app.message = "main actor: \(width)"
          return app
        }

        var body: some Scene { Window("Probe") { Text("Probe") } }
        func formatSummary(for result: AppRunResult) -> String? { message }
      }
      """#
  }
#endif
