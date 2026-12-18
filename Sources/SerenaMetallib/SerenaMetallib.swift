internal import ArgumentParser

#if canImport(Subprocess)
  private import SerenaCore
  private import SerenaMetal
  private import Subprocess
  #if canImport(FoundationEssentials)
    private import FoundationEssentials
  #else
    private import Foundation
  #endif
#endif

@main
struct SerenaMetallib: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena-metallib",
    abstract: "Export Serena's unified Metal shaders or compile them with Xcode on macOS."
  )

  enum SDK: String, ExpressibleByArgument, CaseIterable {
    case macosx
    case iphoneos
  }

  @Option(help: "Output directory (default: SERENA_METALLIB_OUT_DIR or .build/metallib).")
  var outDir: String?

  @Option(help: "Use an existing UTF-8 .metal file instead of Serena's unified source.")
  var msl: String?

  @Option(help: "Apple SDK for xcrun.")
  var sdk: SDK = .macosx

  @Option(help: "Minimum macOS or iOS deployment version.")
  var deploymentTarget: String?

  @Flag(help: "Export only serena_unified.metal and its .sha sidecar.")
  var emitMslOnly = false

  #if canImport(Subprocess)
    func run() async throws {
      #if !os(macOS)
        guard emitMslOnly else {
          throw ValidationError(
            "Metal compilation requires macOS. Use --emit-msl-only to export MSL.")
        }
      #endif
      let source =
        try msl.map { try String(contentsOf: URL(fileURLWithPath: $0), encoding: .utf8) }
        ?? MetalShaders.unifiedMSLSource
      let configured = SerenaConfiguration.trimmedString(forKey: "SERENA_METALLIB_OUT_DIR")
      let directory = URL(
        fileURLWithPath: outDir ?? configured ?? ".build/metallib", isDirectory: true)
      let base = directory.appendingPathComponent("serena_unified")
      let metal = base.appendingPathExtension("metal")
      let bytes = Data(source.utf8)
      let hash = MetalShaders.sourceHashHex(source)
      let sidecar = "fnv1a64=\(hash)\nmsl_sha256=\(try await sha256(bytes))\n"
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try bytes.write(to: metal, options: .atomic)
      #if os(macOS)
        if !emitMslOnly {
          let library = base.appendingPathExtension("metallib")
          let compiled = try await compile(metal)
          let complete = sidecar + "metallib_sha256=\(try await sha256(compiled))\n"
          try compiled.write(to: library, options: .atomic)
          try Data(complete.utf8).write(to: library.appendingPathExtension("sha"), options: .atomic)
          print("Compiled \(library.path) (fnv1a64=\(hash))")
          return
        }
      #endif
      try Data(sidecar.utf8).write(to: metal.appendingPathExtension("sha"), options: .atomic)
      print("Exported \(metal.path) (fnv1a64=\(hash))")
    }

    private func sha256(_ bytes: Data) async throws -> String {
      #if os(macOS)
        let tool = Executable.name("shasum")
        let arguments: Arguments = ["-a", "256"]
      #else
        let tool = Executable.name("sha256sum")
        let arguments: Arguments = []
      #endif
      let result = try await Subprocess.run(
        tool, arguments: arguments, input: .array(Array(bytes)),
        output: .string(limit: 1024), error: .currentStandardError
      )
      guard result.terminationStatus.isSuccess,
        let digest = result.standardOutput.split(whereSeparator: \.isWhitespace).first,
        digest.count == 64, digest.allSatisfy(\.isHexDigit)
      else { throw ValidationError("Could not compute SHA-256 digest.") }
      return String(digest)
    }

    #if os(macOS)
      private func compile(_ metal: URL) async throws -> Data {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let air = temp.appendingPathComponent("serena_unified.air")
        let library = temp.appendingPathComponent("serena_unified.metallib")
        var flags = ["-c", "-O2", "-ffast-math", "-std=metal2.4"]
        if let deploymentTarget {
          let platform = sdk == .iphoneos ? "ios" : "macosx"
          flags.append("-m\(platform)-version-min=\(deploymentTarget)")
        }
        try await xcrun("metal", flags + [metal.path, "-o", air.path])
        try await xcrun("metallib", [air.path, "-o", library.path])
        return try Data(contentsOf: library)
      }

      private func xcrun(_ tool: String, _ arguments: [String]) async throws {
        let result = try await Subprocess.run(
          .name("xcrun"), arguments: Arguments(["-sdk", sdk.rawValue, tool] + arguments),
          output: .currentStandardOutput, error: .currentStandardError
        )
        guard result.terminationStatus.isSuccess else {
          throw ValidationError(
            "xcrun \(tool) failed. Check Xcode's Metal Toolchain "
              + "(xcodebuild -downloadComponent MetalToolchain) or use --emit-msl-only."
          )
        }
      }
    #endif
  #else
    func run() async throws {
      throw ValidationError("SHA-256 subprocess calculation is unavailable on this platform.")
    }
  #endif
}
