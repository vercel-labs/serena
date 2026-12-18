private import SerenaCore
private import SerenaInspector

#if canImport(Subprocess)
  private import Subprocess
  #if canImport(System)
    private import System
  #else
    private import SystemPackage
  #endif
#endif

extension Doctor {
  static func projectChecks(
    _ options: PackageOptions, canRunSwift: Bool, timeout: Duration = .seconds(30)
  ) async -> [DoctorCheck] {
    let path = PackageFileSystem.joinPath(options.packagePath, "Package.swift")
    guard PackageFileSystem.isRegularFile(at: path) else {
      return [
        .init(
          "package", .error, "Package.swift not found at \(path).",
          remedy: "Run from a Swift package or pass --package-path <directory>."
        )
      ]
    }
    guard canRunSwift else {
      return [.init("package", .info, "Skipping package evaluation until Swift is available.")]
    }
    let probe = await DoctorProbe.run(
      "swift", ["package", "dump-package"], in: options.packagePath, timeout: timeout
    )
    if let timeout = probe.timeoutCheck("package", command: "swift package dump-package") {
      return [timeout]
    }
    guard let dump = probe.output,
      let package = try? JSONValue.parse(dump),
      let executables = try? AppPackager.parseExecutableProducts(fromDumpPackageJSON: dump)
    else {
      return [
        .init(
          "package", .error, "SwiftPM could not evaluate Package.swift.",
          remedy: "Run swift package dump-package in the package directory and fix any errors."
        )
      ]
    }
    return [productCheck(options.product, executables: executables), dependencyCheck(package)]
  }

  static func productCheck(_ product: String?, executables: [String]) -> DoctorCheck {
    if let product, !executables.contains(product) {
      return .init(
        "package", .error, "The manifest product '\(product)' is not an executable.",
        remedy: "Set product in serena.json to an executable from Package.swift."
      )
    }
    guard let name = product ?? executables.first else {
      return .init(
        "package", .error, "No executable in Package.swift.",
        remedy: "Declare an executable target for the app in Package.swift."
      )
    }
    if product == nil, executables.count > 1 {
      return .init(
        "package", .warning, "Package.swift declares multiple executables.",
        remedy: "Set product in serena.json or pass --product <name> to serena package."
      )
    }
    return .init("package", .pass, "SwiftPM executable: \(name).")
  }

  private static func dependencyCheck(_ package: JSONValue) -> DoctorCheck {
    let dependencies = package["dependencies"]?.arrayValue ?? []
    let locals = dependencies.flatMap { $0["fileSystem"]?.arrayValue ?? [] }
    let missing = locals.compactMap { dependency -> String? in
      guard let path = dependency["path"]?.stringValue,
        !PackageFileSystem.isRegularFile(at: PackageFileSystem.joinPath(path, "Package.swift"))
      else { return nil }
      return dependency["identity"]?.stringValue ?? "unknown"
    }
    if !missing.isEmpty {
      return .init(
        "dependencies", .error, "Missing local packages: \(missing.joined(separator: ", ")).",
        remedy: "Check out the dependencies or correct the .package(path:) entries."
      )
    }
    let targets = package["targets"]?.arrayValue ?? []
    let usesSerena = targets.contains { target in
      if target["name"]?.stringValue == "Serena" { return true }
      return target["dependencies"]?.arrayValue?.contains { reference in
        let name = reference["product"]?[0] ?? reference["byName"]?[0]
        return name?.stringValue == "Serena" || name?.stringValue == "SerenaDesktop"
      } == true
    }
    if !usesSerena {
      return .init(
        "dependencies", .warning, "No direct Serena or SerenaDesktop product reference found.",
        remedy: "Check the app target's dependencies in Package.swift."
      )
    }
    return .init(
      "dependencies", .pass,
      "\(dependencies.count) declared, \(locals.count) local manifests found; remote packages "
        + "not resolved."
    )
  }
}

/// Swiftly selects .swift-version before SwiftPM parses its arguments. Run each probe from the
/// package directory, with a deadline and an isolated process group for cancellation and teardown.
enum DoctorProbe: Sendable {
  case success(String)
  case failed, timedOut

  var output: String? {
    if case .success(let text) = self { return text }
    return nil
  }

  func timeoutCheck(_ id: String, command: String) -> DoctorCheck? {
    guard case .timedOut = self else { return nil }
    return .init(
      id, .error, "Timed out running \(command).",
      remedy: "Run \(command) in the package directory and check for a stalled command."
    )
  }

  static func run(
    _ name: String, _ arguments: [String], in directory: String?, timeout: Duration = .seconds(10)
  ) async -> Self {
    await withTaskGroup(of: ProbeMachine.Event.self) { tasks in
      var machine = StateMachineRunner<ProbeMachine>(initialState: nil)
      guard case .one(.launch(let token)) = machine.send(.start) else { return .failed }
      tasks.addTask {
        let result = await execute(name, arguments, in: directory)
        return .completed(token, result)
      }
      tasks.addTask {
        do {
          try await Task.sleep(for: timeout)
          return .completed(token, .timedOut)
        } catch {
          return .completed(token, .failed)
        }
      }
      for await event in tasks {
        if case .one(.finish(let result)) = machine.send(event) {
          tasks.cancelAll()
          return result
        }
      }
      return .failed
    }
  }

  private static func execute(_ name: String, _ arguments: [String], in directory: String?) async
    -> Self
  {
    #if canImport(Subprocess)
      var platform = PlatformOptions()
      #if os(Windows)
        platform.createProcessGroup = true
      #else
        platform.processGroupID = 0
      #endif
      platform.teardownSequence = [
        .gracefulShutDown(toProcessGroup: true, allowedDurationToNextStep: .milliseconds(250))
      ]
      do {
        try Task.checkCancellation()
        let result = try await Subprocess.run(
          .name(name), arguments: Arguments(arguments),
          workingDirectory: directory.map { FilePath($0) },
          platformOptions: platform,
          output: .string(limit: PackageCommandRunner.defaultOutputLimit),
          error: .discarded
        )
        return result.terminationStatus.isSuccess ? .success(result.standardOutput) : .failed
      } catch {
        return .failed
      }
    #else
      _ = (name, arguments, directory)
      return .failed
    #endif
  }
}

private enum ProbeMachine: StateMachine {
  enum Event: Sendable {
    case start
    case completed(Attempt, DoctorProbe)
  }

  enum Effect: Sendable {
    case launch(Attempt)
    case finish(DoctorProbe)
  }

  static func step(
    state: inout Attempt?, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .start:
      let token = sequence.next()
      state = token
      return .one(.launch(token))
    case .completed(let token, let result):
      guard state == token else { return .none }
      state = nil
      return .one(.finish(result))
    }
  }
}
