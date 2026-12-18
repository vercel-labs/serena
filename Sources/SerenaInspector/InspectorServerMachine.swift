package import SerenaCore

/// Transport endpoint for Serena's embedded live agent inspector server and client.
public enum InspectorTransport: Sendable, Equatable, CustomStringConvertible {
  case unixDomainSocket(path: String)
  case loopbackTCP(host: String = "127.0.0.1", port: Int = 0)

  public var description: String {
    switch self {
    case .unixDomainSocket(let path):
      return "unix://\(path)"
    case .loopbackTCP(let host, let port):
      return "tcp://\(host):\(port)"
    }
  }
}

/// Lifecycle and transport safety errors thrown by `InspectorServer`.
public enum InspectorServerError: Error, Sendable, Equatable {
  case alreadyRunning
  case missingBoundAddress
  case stoppedBeforeBind
  case unixSocketPathNotASocket(path: String)
  case unixSocketCleanupFailed(path: String, errno: Int32)
  case nonLoopbackHostRejected(host: String)
}

#if !canImport(NIOPosix)
  /// Error thrown when POSIX socket transport is requested on a platform without `NIOPosix`.
  internal struct InspectorTransportUnavailableError: Error, Sendable, Equatable,
    CustomStringConvertible
  {
    let operation: String

    var description: String {
      "\(operation) requires NIOPosix socket transport, which is unavailable on this platform"
    }
  }
#endif

/// Deterministic `Attempt`-fenced lifecycle state machine governing `InspectorServer` startup,
/// listening, graceful shutdown, and restartability.
package enum InspectorServerMachine: StateMachine {
  package enum State: Sendable, Equatable {
    case idle
    case starting(Attempt)
    case listening(Attempt)
    case stopping(Attempt)
    case stopped

    package var activeAttempt: Attempt? {
      switch self {
      case .starting(let attempt), .listening(let attempt), .stopping(let attempt):
        return attempt
      case .idle, .stopped:
        return nil
      }
    }

    package var isListening: Bool {
      if case .listening = self { return true }
      return false
    }

    package var isAcceptingConnections: Bool {
      isListening
    }
  }

  package enum Event: Sendable, Equatable {
    case start
    case bindSucceeded(attempt: Attempt)
    case bindFailed(attempt: Attempt)
    case shutdownRequested(attempt: Attempt)
    case shutdownCompleted(attempt: Attempt)
  }

  package enum Effect: Sendable, Equatable {
    case beginBind(Attempt)
    case publishAddress(Attempt)
    case publishBindFailure(Attempt)
    case closeStaleChannel(Attempt)
    case beginShutdown(Attempt)
    case completeShutdown(Attempt)
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .start), (.stopped, .start):
      let attempt = sequence.next()
      state = .starting(attempt)
      return .one(.beginBind(attempt))
    case (.starting(let active), .bindSucceeded(let attempt)):
      guard active == attempt else {
        return .one(.closeStaleChannel(attempt))
      }
      state = .listening(active)
      return .one(.publishAddress(active))
    case (_, .bindSucceeded(let attempt)):
      return .one(.closeStaleChannel(attempt))
    case (.starting(let active), .bindFailed(let attempt)):
      guard active == attempt else { return .none }
      state = .stopped
      return .one(.publishBindFailure(active))
    case (.starting(let active), .shutdownRequested(let attempt)),
      (.listening(let active), .shutdownRequested(let attempt)):
      guard active == attempt else { return .none }
      state = .stopping(active)
      return .one(.beginShutdown(active))
    case (.stopping(let active), .shutdownCompleted(let attempt)):
      guard active == attempt else { return .none }
      state = .stopped
      return .one(.completeShutdown(active))
    default:
      return .none
    }
  }
}

extension InspectorServer {
  /// Normalizes a bracketed IPv6 loopback host such as `[::1]` into `::1`.
  package static func normalizeLoopbackHost(_ host: String) -> String {
    if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
      return String(host.dropFirst().dropLast())
    }
    return host
  }

  /// Formats a loopback `(host, port)` pair for CLI flags and env vars (`[::1]:port` for IPv6).
  package static func formatLoopbackEndpoint(host: String, port: Int) -> String {
    let normalized = Self.normalizeLoopbackHost(host)
    if normalized.contains(":") {
      return "[\(normalized)]:\(port)"
    }
    return "\(normalized):\(port)"
  }

  /// Returns `true` when `host` resolves strictly to a local loopback address (`127.x.y.z`,
  /// `localhost`, or IPv6 `::1`).
  package static func isLoopbackHost(_ host: String) -> Bool {
    let lower = host.lowercased()
    if lower == "localhost" || lower == "::1" || lower == "[::1]" || lower == "0:0:0:0:0:0:0:1" {
      return true
    }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "127" else {
      return false
    }
    for octet in parts.dropFirst() {
      guard !octet.isEmpty, octet.count <= 3 else { return false }
      guard octet.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return false }
      guard let value = Int(octet), value >= 0 && value <= 255 else { return false }
    }
    return true
  }
}
