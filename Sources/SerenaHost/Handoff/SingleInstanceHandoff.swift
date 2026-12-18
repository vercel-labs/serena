package import SerenaCore
internal import SerenaHostSPI

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

/// Pure lifecycle state machine governing single-instance handoff server startup, shutdown,
/// re-entrant self-stop from worker callbacks, and concurrent teardown waiters.
package enum SingleInstanceServerMachine: StateMachine {
  /// Thread responsible for closing descriptors, unlinking the socket, and completing teardown.
  package enum TeardownOwner: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case caller
    case worker
  }

  /// Explicit server lifecycle phase.
  package enum State: BitwiseCopyable, Sendable, Equatable, Hashable {
    case starting
    case running
    case stopping(TeardownOwner)
    case stopped
  }

  /// Lifecycle transition input consumed by `SingleInstanceServerMachine.step`.
  package enum Event: Sendable, Equatable, Hashable {
    case started
    case startFailed
    case stopRequested(fromWorker: Bool)
    case workerExited
    case teardownCompleted
  }

  /// Ordered side effect emitted by a lifecycle transition.
  package enum Effect: Sendable, Equatable, Hashable {
    case wakeWorker
    case joinAndTeardown
    case detachWorker
    case waitForStopped
    case closeResources
    case broadcastStopped
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.starting, .started):
      _ = sequence.next()
      state = .running
      return .none

    case (.starting, .startFailed):
      _ = sequence.next()
      state = .stopped
      return .two(.closeResources, .broadcastStopped)

    case (.starting, .stopRequested(fromWorker: false)),
      (.running, .stopRequested(fromWorker: false)):
      _ = sequence.next()
      state = .stopping(.caller)
      return .two(.wakeWorker, .joinAndTeardown)

    case (.starting, .stopRequested(fromWorker: true)),
      (.running, .stopRequested(fromWorker: true)):
      _ = sequence.next()
      state = .stopping(.worker)
      return .two(.wakeWorker, .detachWorker)

    case (.stopping, .stopRequested(fromWorker: false)):
      return .one(.waitForStopped)

    case (.stopping, .stopRequested(fromWorker: true)):
      return .none

    case (.running, .workerExited):
      _ = sequence.next()
      state = .stopping(.worker)
      return .two(.detachWorker, .closeResources)

    case (.stopping(.worker), .workerExited):
      return .one(.closeResources)

    case (.stopping(.caller), .workerExited):
      return .none

    case (.stopping, .teardownCompleted):
      _ = sequence.next()
      state = .stopped
      return .one(.broadcastStopped)

    default:
      return .none
    }
  }
}

/// Cross-platform single-instance URI handoff server and client using POSIX Unix domain sockets
/// on macOS/Linux and Windows named pipes (`\\.\pipe\serena-handoff-<hash>`) on Windows.
@safe
package enum SingleInstanceHandoff {
  /// Upper bound on POSIX Unix domain socket paths for cross-platform `sun_path` safety.
  package static let maxSocketPathBytes: Int = 100

  /// Maximum number of URIs accepted or forwarded per handoff connection.
  package static let maxForwardedURLs: Int = 64

  /// Maximum payload size read per connection (`64 * (4096 + 1)` bytes).
  internal static let maxPayloadBytes: Int =
    maxForwardedURLs * (OpenURLValidator.maxURLByteCount + 1)

  /// Deterministic 64-bit FNV-1a hash of `text` used to derive bounded socket/pipe names.
  package static func fnv1a64(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    return hash
  }

  /// Formats a 64-bit hash as 16 lowercase hexadecimal characters.
  internal static func hex16(_ value: UInt64) -> String {
    let digits: [UInt8] = Array("0123456789abcdef".utf8)
    var out = [UInt8](repeating: 0, count: 16)
    var v = value
    for idx in stride(from: 15, through: 0, by: -1) {
      out[idx] = digits[Int(v & 0xF)]
      v >>= 4
    }
    return String(decoding: out, as: UTF8.self)
  }

  /// Computes a deterministic bounded IPC path (`<= 100` UTF-8 bytes on POSIX, named pipe on
  /// Windows) for `identifier` inside `directory` (or the OS runtime/temp directory, falling back
  /// to a per-UID `0o700` directory under `/tmp`).
  package static func socketPath(
    forIdentifier identifier: String,
    directory: String? = nil
  ) -> String {
    let key = identifier.trimmingASCIIWhitespace().isEmpty ? "serena.app" : identifier
    let tag = hex16(fnv1a64(key))
    #if os(Windows)
      _ = directory
      return "\\\\.\\pipe\\serena-handoff-\(tag)"
    #else
      let filename = "s-\(tag).sock"
      let uidFallback = "\(uidScopedTmpDirectory())/\(filename)"
      if let baseDir = resolveBaseDirectory(explicit: directory) {
        let candidate = "\(baseDir)/\(filename)"
        if candidate.utf8.count <= maxSocketPathBytes {
          return candidate
        }
      }
      return uidFallback
    #endif
  }

  /// Attempts to connect to an already-running primary instance and forward `urls` with a bounded
  /// cumulative timeout, returning `true` only when the primary acknowledges receipt (`OK\n`).
  @discardableResult
  package static func tryForwardURLs(
    _ urls: [String],
    identifier: String,
    directory: String? = nil,
    allowedSchemes: [String] = [],
    allowHTTP: Bool = false,
    timeoutMilliseconds: Int32 = 250
  ) -> Bool {
    let sanitized = sanitizeURLList(urls, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP)
    guard !sanitized.isEmpty else { return false }
    let payload = encodePayload(sanitized)
    let path = socketPath(forIdentifier: identifier, directory: directory)
    let clampedTimeout = max(timeoutMilliseconds, 10)
    #if canImport(Darwin) || os(Linux)
      return tryForwardPOSIX(payload: payload, path: path, timeoutMs: clampedTimeout)
    #elseif os(Windows)
      return tryForwardWindows(payload: payload, pipeName: path, timeoutMs: clampedTimeout)
    #else
      _ = (payload, path, clampedTimeout)
      return false
    #endif
  }

  /// Starts a background single-instance handoff server bound to `socketPath(forIdentifier:)`.
  ///
  /// Recovers stale POSIX sockets only after confirming `lstat` reports an owner-matched
  /// `S_IFSOCK` (never following symlinks) and non-blocking `connect()` returns `ECONNREFUSED`;
  /// never steals an actively listening server.
  package static func startServer(
    identifier: String,
    directory: String? = nil,
    allowedSchemes: [String] = [],
    allowHTTP: Bool = false,
    onURLs: @escaping @Sendable ([String]) -> Void,
    wake: @escaping @Sendable () -> Void
  ) -> SingleInstanceHandoffServer? {
    let path = socketPath(forIdentifier: identifier, directory: directory)
    #if canImport(Darwin) || os(Linux)
      return SingleInstancePOSIXCore.start(
        path: path,
        allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP,
        onURLs: onURLs,
        wake: wake
      ).map { SingleInstanceHandoffServer(socketPath: path, posixCore: $0) }
    #elseif os(Windows)
      return SingleInstanceWindowsCore.start(
        pipeName: path,
        allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP,
        onURLs: onURLs,
        wake: wake
      ).map { SingleInstanceHandoffServer(socketPath: path, windowsCore: $0) }
    #else
      _ = (path, allowedSchemes, allowHTTP, onURLs, wake)
      return nil
    #endif
  }

  internal static func sanitizeURLList(
    _ urls: [String],
    allowedSchemes: [String],
    allowHTTP: Bool
  ) -> [String] {
    var result: [String] = []
    result.reserveCapacity(min(urls.count, maxForwardedURLs))
    for url in urls {
      guard result.count < maxForwardedURLs else { break }
      if let valid = OpenURLValidator.validate(
        url, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP
      ) {
        result.append(valid)
      }
    }
    return result
  }

  internal static func encodePayload(_ urls: [String]) -> [UInt8] {
    var bytes: [UInt8] = []
    for url in urls {
      bytes.append(contentsOf: url.utf8)
      bytes.append(0x0A)
    }
    return bytes
  }

  internal static func parseForwardedPayload(
    _ bytes: [UInt8],
    allowedSchemes: [String],
    allowHTTP: Bool
  ) -> [String] {
    var results: [String] = []
    var start = 0
    for idx in bytes.indices where bytes[idx] == 0x0A {
      if results.count >= maxForwardedURLs { break }
      appendValidatedLine(
        bytes, start: start, end: idx, allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP, into: &results
      )
      start = idx + 1
    }
    if start < bytes.count && results.count < maxForwardedURLs {
      appendValidatedLine(
        bytes, start: start, end: bytes.count, allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP, into: &results
      )
    }
    return results
  }

  internal static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int32 {
    let remaining = deadline - ContinuousClock.now
    let c = remaining.components
    let ms = c.seconds * 1_000 + c.attoseconds / 1_000_000_000_000_000
    if ms <= 0 { return 0 }
    return ms >= Int64(Int32.max) ? Int32.max : Int32(ms)
  }

  private static func appendValidatedLine(
    _ bytes: [UInt8],
    start: Int,
    end rawEnd: Int,
    allowedSchemes: [String],
    allowHTTP: Bool,
    into results: inout [String]
  ) {
    var end = rawEnd
    if end > start && bytes[end - 1] == 0x0D { end -= 1 }
    guard end > start else { return }
    let line = String(decoding: bytes[start..<end], as: UTF8.self)
    if let valid = OpenURLValidator.validate(
      line, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP
    ) {
      results.append(valid)
    }
  }

  #if !os(Windows)
    internal static func uidScopedTmpDirectory() -> String {
      #if canImport(Darwin) || os(Linux)
        "/tmp/s-\(getuid())"
      #else
        "/tmp/s-0"
      #endif
    }

    private static func resolveBaseDirectory(explicit: String?) -> String? {
      if let explicit {
        let trimmed = trimTrailingSlashes(explicit.trimmingASCIIWhitespace())
        if !trimmed.isEmpty && !trimmed.utf8.contains(0) {
          return trimmed
        }
      }
      if let xdg = SerenaConfiguration.environmentVariable("XDG_RUNTIME_DIR") {
        let trimmed = trimTrailingSlashes(xdg.trimmingASCIIWhitespace())
        if !trimmed.isEmpty { return trimmed }
      }
      if let tmp = SerenaConfiguration.environmentVariable("TMPDIR") {
        let trimmed = trimTrailingSlashes(tmp.trimmingASCIIWhitespace())
        if !trimmed.isEmpty { return trimmed }
      }
      return nil
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
      var out = path
      while out.count > 1 && out.hasSuffix("/") {
        out.removeLast()
      }
      return out
    }
  #endif

  #if canImport(Darwin) || os(Linux)
    internal static func parentDirectory(of path: String) -> String {
      guard let slash = path.lastIndex(of: "/") else { return "." }
      if slash == path.startIndex { return "/" }
      return String(path[..<slash])
    }
  #endif
}

/// Active single-instance URI handoff server handle supporting idempotent `stop()` and automatic
/// teardown on `deinit` with zero leaked descriptors or lingering socket files.
@safe
package final class SingleInstanceHandoffServer: Sendable {
  package let socketPath: String

  #if canImport(Darwin) || os(Linux)
    private let posixCore: SingleInstancePOSIXCore

    internal init(socketPath: String, posixCore: SingleInstancePOSIXCore) {
      self.socketPath = socketPath
      self.posixCore = posixCore
    }

    package var isRunning: Bool { posixCore.isRunning }
    internal var hasOpenDescriptors: Bool { posixCore.hasOpenDescriptors }

    package func stop() { posixCore.stop() }
  #elseif os(Windows)
    private let windowsCore: SingleInstanceWindowsCore

    internal init(socketPath: String, windowsCore: SingleInstanceWindowsCore) {
      self.socketPath = socketPath
      self.windowsCore = windowsCore
    }

    package var isRunning: Bool { windowsCore.isRunning }
    internal var hasOpenDescriptors: Bool { windowsCore.hasOpenDescriptors }

    package func stop() { windowsCore.stop() }
  #else
    internal init(socketPath: String) {
      self.socketPath = socketPath
    }

    package var isRunning: Bool { false }
    internal var hasOpenDescriptors: Bool { false }
    package func stop() {}
  #endif

  deinit {
    stop()
  }
}
