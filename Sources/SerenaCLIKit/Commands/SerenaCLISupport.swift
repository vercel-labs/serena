package import ArgumentParser
package import Logging
private import SerenaCore
internal import UnixSignals

/// Shared metadata for the `serena` CLI executable.
package enum SerenaCLIInfo: Sendable {
  internal static let semanticVersion = "0.2.0"
  internal static let minimumSwift = [6, 4, 4]
  package static let minimumSwiftVersion = minimumSwift.map(String.init).joined(separator: ".")
  package static let version = "serena \(semanticVersion) (Swift \(minimumSwiftVersion)+)"
}

/// Global CLI options accepted by `serena` and its subcommands.
package struct SerenaGlobalOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("log-level"),
    help: ArgumentHelp(
      "Log level: trace, debug, info, notice, warning, error, or critical.",
      valueName: "level"
    ),
    transform: Self.parseLogLevel
  )
  package var logLevel: Logger.Level?

  package init() {}

  private static func parseLogLevel(_ raw: String) throws -> Logger.Level {
    guard let level = SerenaLogging.parseLogLevel(raw) else {
      throw ValidationError(
        "Invalid --log-level '\(raw)'; expected trace, debug, info, notice, warning, error, "
          + "or critical"
      )
    }
    return level
  }
}

/// Cross-platform graceful shutdown signal defaults for `ServiceGroup`.
internal enum LifecycleSignals {
  internal static var gracefulShutdown: [UnixSignal] {
    #if os(Windows) || os(WASI)
      []
    #else
      [.sigint, .sigterm]
    #endif
  }
}
