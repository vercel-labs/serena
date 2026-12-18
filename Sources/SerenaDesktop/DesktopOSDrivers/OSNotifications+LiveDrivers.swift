private import SerenaCore
package import SerenaHostSPI
private import Synchronization

#if canImport(Subprocess)
  private import Subprocess
#endif

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `OSNotificationDriver`.
package enum OSNotificationDriverFactory {
  package static func makeDefault() -> any OSNotificationDriver {
    #if os(macOS)
      return MacOSNotificationDriver()
    #elseif os(Linux)
      return LinuxOSNotificationDriver()
    #else
      return UnsupportedOSNotificationDriver()
    #endif
  }
}

/// Linux desktop notification driver using `Subprocess` to invoke `notify-send` cleanly with
/// direct argv arrays (zero shell invocation / zero shell injection).
package final class LinuxOSNotificationDriver: OSNotificationDriver, Sendable {
  package let appName: String
  private let responses = Mutex<[OSNotificationResponse]>([])

  package init(appName: String = "Serena") {
    self.appName = Self.sanitizeAppName(appName)
  }

  /// Strips NUL/control characters from an application name, defaulting to `"Serena"` if empty.
  package static func sanitizeAppName(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let trimmed = String(String.UnicodeScalarView(filtered)).trimmingASCIIWhitespace()
    return trimmed.isEmpty ? "Serena" : trimmed
  }

  /// Builds argv arguments for `notify-send` with `--` termination before positional summary/body.
  package static func buildNotifySendArguments(
    _ spec: OSNotificationSpec,
    appName: String = "Serena"
  ) -> [String] {
    var args = ["--app-name=\(sanitizeAppName(appName))"]
    for action in spec.actions where !action.id.isEmpty && !action.title.isEmpty {
      let cleanID = action.id.replacingControlAndEquals()
      let cleanTitle = action.title.replacingControlChars()
      if !cleanID.isEmpty && !cleanTitle.isEmpty {
        args.append("--action=\(cleanID)=\(cleanTitle)")
      }
    }
    args.append("--")
    args.append(spec.title.replacingControlChars())
    let combinedBody: String
    if let sub = spec.subtitle, !sub.isEmpty {
      combinedBody = spec.body.isEmpty ? sub : "\(sub)\n\(spec.body)"
    } else {
      combinedBody = spec.body
    }
    if !combinedBody.isEmpty {
      args.append(combinedBody.replacingControlChars())
    }
    return args
  }

  package func recordActionResponse(
    notificationID: String,
    actionID: String,
    wake: (@Sendable () -> Void)?
  ) {
    let trimmed = actionID.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    responses.withLock {
      $0.append(OSNotificationResponse(notificationID: notificationID, actionID: trimmed))
    }
    wake?()
  }

  package func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus {
    guard !spec.id.isEmpty && !spec.title.isEmpty else {
      return .failed("Notification id and title must be non-empty")
    }
    #if canImport(Subprocess)
      let args = Self.buildNotifySendArguments(spec, appName: appName)
      do {
        let result = try await Subprocess.run(
          Executable.name("notify-send"),
          arguments: Arguments(args),
          output: .string(limit: 65_536),
          error: .string(limit: 65_536)
        )
        guard result.terminationStatus.isSuccess else {
          return .failed(result.standardError.trimmingASCIIWhitespace())
        }
        recordActionResponse(
          notificationID: spec.id,
          actionID: result.standardOutput,
          wake: wake
        )
        return .delivered
      } catch {
        return .unsupported
      }
    #else
      _ = wake
      return .unsupported
    #endif
  }

  package func drainResponses() -> [OSNotificationResponse] {
    responses.withLock { current in
      guard !current.isEmpty else { return [] }
      var drained: [OSNotificationResponse] = []
      swap(&drained, &current)
      return drained
    }
  }

  package func shutdown() {
    responses.withLock { $0.removeAll(keepingCapacity: false) }
  }
}

extension String {
  fileprivate func replacingControlChars() -> String {
    let filtered = unicodeScalars.filter {
      $0.value >= 0x20 || $0.value == 0x0A || $0.value == 0x09
    }
    return String(String.UnicodeScalarView(filtered))
  }

  fileprivate func replacingControlAndEquals() -> String {
    let filtered = unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F && $0 != "=" }
    return String(String.UnicodeScalarView(filtered))
  }
}
