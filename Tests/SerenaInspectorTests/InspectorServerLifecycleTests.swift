#if canImport(NIOPosix)
  import Logging
  import NIOCore
  import SerenaInspector
  import ServiceLifecycle
  import Synchronization
  import Testing

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #elseif canImport(Android)
    import Android
  #endif

  private struct CapturedLogEntry: Sendable {
    let level: Logger.Level
    let message: String
    let errorDescription: String?
    let metadata: Logger.Metadata
  }

  private struct CapturingLogHandler: LogHandler {
    private final class Store: Sendable {
      private let entries = Mutex<[CapturedLogEntry]>([])

      func append(_ entry: CapturedLogEntry) {
        entries.withLock { $0.append(entry) }
      }

      func snapshot() -> [CapturedLogEntry] {
        entries.withLock { $0 }
      }
    }

    var metadata: Logger.Metadata = [:]
    var metadataProvider: Logger.MetadataProvider?
    var logLevel: Logger.Level = .debug
    private let store = Store()

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
      get { metadata[key] }
      set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
      var merged = metadata
      if let provided = metadataProvider?.get() {
        merged.merge(provided) { _, rhs in rhs }
      }
      if let eventMetadata = event.metadata {
        merged.merge(eventMetadata) { _, rhs in rhs }
      }
      store.append(
        CapturedLogEntry(
          level: event.level,
          message: event.message.description,
          errorDescription: event.error.map { String(describing: $0) },
          metadata: merged
        )
      )
    }

    func snapshot() -> [CapturedLogEntry] {
      store.snapshot()
    }
  }

  private struct TestHandlerFailure: Error, Sendable, CustomStringConvertible {
    let detail: String
    var description: String { detail }
  }

  private final class SlowCancelObservingTarget: InspectorTarget {
    private struct State: Sendable {
      var startedCount: Int = 0
      var cancelledCount: Int = 0
      var startWaiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = Mutex(State())

    func handle(method: String, params: JSONValue?) async throws -> JSONValue {
      if method == "slow" {
        recordStart()
        do {
          try await Task.sleep(for: .seconds(60))
          return .object(["completed": .bool(true)])
        } catch is CancellationError {
          recordCancel()
          throw CancellationError()
        }
      }
      return .object(["method": .string(method)])
    }

    func waitUntilStarted(count expected: Int) async {
      await withCheckedContinuation { continuation in
        let ready: Bool = state.withLock { current in
          if current.startedCount >= expected {
            return true
          }
          current.startWaiters.append((expected, continuation))
          return false
        }
        if ready {
          continuation.resume()
        }
      }
    }

    var cancelledCount: Int {
      state.withLock { $0.cancelledCount }
    }

    private func recordStart() {
      let toResume: [CheckedContinuation<Void, Never>] = state.withLock { current in
        current.startedCount += 1
        var ready: [CheckedContinuation<Void, Never>] = []
        current.startWaiters.removeAll { waiter in
          if current.startedCount >= waiter.targetCount {
            ready.append(waiter.continuation)
            return true
          }
          return false
        }
        return ready
      }
      for continuation in toResume {
        continuation.resume()
      }
    }

    private func recordCancel() {
      state.withLock { $0.cancelledCount += 1 }
    }
  }

  private struct LoggingProbeTarget: InspectorTarget {
    func handle(method: String, params: JSONValue?) async throws -> JSONValue {
      switch method {
      case "probe":
        Logger.current.debug("target-probe-executed")
        return .object(["ok": .bool(true)])
      case "rpc.error":
        throw JSONRPCError.makeInvalidParams("bad test param")
      case "internal.fail":
        throw TestHandlerFailure(detail: "synthetic-target-failure")
      default:
        return .object(["method": .string(method)])
      }
    }
  }

  @safe
  private enum LifecycleSocketFS {
    static func uniquePath() -> String {
      let suffix = UInt32.random(in: 100_000...999_999)
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        let pid = Int32(getpid())
        return "/tmp/serena-lifecycle-\(pid)-\(suffix).sock"
      #else
        return "/tmp/serena-lifecycle-0-\(suffix).sock"
      #endif
    }

    static func exists(_ path: String) -> Bool {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        path.withCString { pointer in
          unsafe access(pointer, F_OK) == 0
        }
      #else
        return false
      #endif
    }
  }

  private func makeNoOpLogger() -> Logger {
    Logger(label: "serena.test.noop") { _ in SwiftLogNoOpLogHandler() }
  }

  @Suite("InspectorServer Lifecycle, Restartability, & Structured Logging")
  struct InspectorServerLifecycleTests {
    @Test(
      "Graceful shutdown cancels concurrent in-flight slow RPC requests cleanly without hanging")
    func gracefulShutdownCancelsInFlightSlowRequests() async throws {
      let target = SlowCancelObservingTarget()
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: target,
        logger: makeNoOpLogger()
      )
      let group = ServiceGroup(services: [server], logger: makeNoOpLogger())
      let groupTask = Task { try await group.run() }

      _ = try await server.waitUntilListening()
      let port = try #require(server.boundPort)
      let transport = InspectorTransport.loopbackTCP(host: "127.0.0.1", port: port)

      let clientA = try await InspectorClient.connect(to: transport)
      let clientB = try await InspectorClient.connect(to: transport)

      let slowCallA = Task { try await clientA.call(method: "slow") }
      let slowCallB = Task { try await clientB.call(method: "slow") }

      await target.waitUntilStarted(count: 2)

      let start = ContinuousClock.now
      await group.triggerGracefulShutdown()
      try await groupTask.value
      let elapsed = ContinuousClock.now - start

      #expect(elapsed < .seconds(5))
      #expect(target.cancelledCount == 2)
      #expect(server.boundAddress == nil)
      #expect(server.boundPort == nil)

      await #expect(throws: (any Error).self) {
        _ = try await slowCallA.value
      }
      await #expect(throws: (any Error).self) {
        _ = try await slowCallB.value
      }

      await clientA.close()
      await clientB.close()
    }

    @Test("InspectorServer restarts cleanly across sequential runs on loopback TCP")
    func loopbackTCPRestartsCleanlyAcrossRuns() async throws {
      let target = LoggingProbeTarget()
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: target,
        logger: makeNoOpLogger()
      )

      let group1 = ServiceGroup(services: [server], logger: makeNoOpLogger())
      let group1Task = Task { try await group1.run() }
      let address1 = try await server.waitUntilListening()
      let port1 = try #require(server.boundPort)
      #expect(port1 > 0)
      #expect(server.boundAddress == address1)

      let client1 = try await InspectorClient.connect(
        to: .loopbackTCP(host: "127.0.0.1", port: port1)
      )
      let reply1 = try await client1.call(method: "probe")
      #expect(reply1["ok"] == .bool(true))

      await group1.triggerGracefulShutdown()
      try await group1Task.value
      await client1.close()
      #expect(server.boundAddress == nil)
      #expect(server.boundPort == nil)

      let preRegisteredWaiter = Task { try await server.waitUntilListening() }
      await Task.yield()

      let group2 = ServiceGroup(services: [server], logger: makeNoOpLogger())
      let group2Task = Task { try await group2.run() }
      let address2 = try await preRegisteredWaiter.value
      let port2 = try #require(server.boundPort)
      #expect(port2 > 0)
      #expect(server.boundAddress == address2)

      let client2 = try await InspectorClient.connect(
        to: .loopbackTCP(host: "127.0.0.1", port: port2)
      )
      let reply2 = try await client2.call(method: "probe")
      #expect(reply2["ok"] == .bool(true))

      await client2.close()
      await group2.triggerGracefulShutdown()
      try await group2Task.value
      #expect(server.boundAddress == nil)
      #expect(server.boundPort == nil)
    }

    @Test("InspectorServer recovers and runs cleanly after a pre-cancelled failed run")
    func serverRecoversAfterPreCancelledRun() async throws {
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: LoggingProbeTarget(),
        logger: makeNoOpLogger()
      )

      let cancelledTask = Task {
        try? await Task.sleep(for: .milliseconds(10))
        try await server.run()
      }
      cancelledTask.cancel()
      do {
        try await cancelledTask.value
        Issue.record("Expected InspectorServerError.stoppedBeforeBind")
      } catch let error as InspectorServerError {
        #expect(error == .stoppedBeforeBind)
      }
      await #expect(throws: InspectorServerError.stoppedBeforeBind) {
        _ = try await server.waitUntilListening()
      }

      let group = ServiceGroup(services: [server], logger: makeNoOpLogger())
      let groupTask = Task { try await group.run() }
      var boundAddress: SocketAddress?
      let deadline = ContinuousClock.now + .seconds(5)
      while boundAddress == nil && ContinuousClock.now < deadline {
        do {
          boundAddress = try await server.waitUntilListening()
        } catch InspectorServerError.stoppedBeforeBind {
          try await Task.sleep(for: .milliseconds(5))
        }
      }
      _ = try #require(boundAddress)
      let port = try #require(server.boundPort)

      let client = try await InspectorClient.connect(
        to: .loopbackTCP(host: "127.0.0.1", port: port)
      )
      let reply = try await client.call(method: "probe")
      #expect(reply["ok"] == .bool(true))

      await client.close()
      await group.triggerGracefulShutdown()
      try await groupTask.value
      #expect(server.boundAddress == nil)
    }

    #if !os(Windows)
      @Test("InspectorServer restarts cleanly on the same Unix Domain Socket path")
      func unixDomainSocketRestartsCleanly() async throws {
        let socketPath = LifecycleSocketFS.uniquePath()
        let server = InspectorServer(
          transport: .unixDomainSocket(path: socketPath),
          target: LoggingProbeTarget(),
          logger: makeNoOpLogger()
        )

        for _ in 0..<2 {
          let group = ServiceGroup(services: [server], logger: makeNoOpLogger())
          let groupTask = Task { try await group.run() }
          _ = try await server.waitUntilListening()
          #expect(LifecycleSocketFS.exists(socketPath))

          let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
          let reply = try await client.call(method: "probe")
          #expect(reply["ok"] == .bool(true))

          await client.close()
          await group.triggerGracefulShutdown()
          try await groupTask.value
          #expect(!LifecycleSocketFS.exists(socketPath))
          #expect(server.boundAddress == nil)
        }
      }
    #endif

    @Test(
      "Default nil logger resolves task-local Logger.current with structured metadata and errors")
    func taskLocalLoggerStructuredMetadataAndErrors() async throws {
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: LoggingProbeTarget()
      )
      let handler = CapturingLogHandler()
      let boundAddress: SocketAddress = try await withLogger(
        logLevel: .debug,
        handler: handler,
        metadata: ["serena.session": "lifecycle-test"]
      ) { _ in
        let group = ServiceGroup(services: [server], logger: makeNoOpLogger())
        let groupTask = Task { try await group.run() }

        let address = try await server.waitUntilListening()
        let port = try #require(server.boundPort)
        let client = try await InspectorClient.connect(
          to: .loopbackTCP(host: "127.0.0.1", port: port)
        )

        _ = try await client.call(method: "probe")
        await #expect(throws: JSONRPCError.self) {
          _ = try await client.call(method: "rpc.error")
        }
        await #expect(throws: JSONRPCError.self) {
          _ = try await client.call(method: "internal.fail")
        }

        await client.close()
        await group.triggerGracefulShutdown()
        try await groupTask.value
        return address
      }

      let entries = handler.snapshot()
      let expectedTransport: Logger.Metadata.Value = "tcp://127.0.0.1:0"
      let expectedAddress: Logger.Metadata.Value = .string("\(boundAddress)")

      let listening = try #require(
        entries.first { $0.level == .info && $0.message == "Serena inspector listening" }
      )
      #expect(listening.metadata["serena.session"] == "lifecycle-test")
      #expect(listening.metadata["serena.component"] == "inspector")
      #expect(listening.metadata["transport"] == expectedTransport)
      #expect(listening.metadata["address"] == expectedAddress)

      let targetProbe = try #require(
        entries.first { $0.message == "target-probe-executed" }
      )
      #expect(targetProbe.metadata["serena.session"] == "lifecycle-test")
      #expect(targetProbe.metadata["serena.component"] == "inspector")
      #expect(targetProbe.metadata["transport"] == expectedTransport)
      #expect(targetProbe.metadata["address"] == expectedAddress)
      #expect(targetProbe.metadata["method"] == "probe")
      #expect(targetProbe.metadata["client"] != nil)

      let rpcErrorEntry = try #require(
        entries.first { $0.level == .debug && $0.message == "Serena inspector RPC error" }
      )
      #expect(rpcErrorEntry.errorDescription?.contains("bad test param") == true)
      #expect(rpcErrorEntry.metadata["method"] == "rpc.error")
      #expect(rpcErrorEntry.metadata["client"] != nil)

      let failureEntry = try #require(
        entries.first { $0.level == .warning && $0.message == "Serena inspector request failed" }
      )
      #expect(failureEntry.errorDescription == "synthetic-target-failure")
      #expect(failureEntry.metadata["serena.component"] == "inspector")
      #expect(failureEntry.metadata["transport"] == expectedTransport)
      #expect(failureEntry.metadata["address"] == expectedAddress)
      #expect(failureEntry.metadata["method"] == "internal.fail")
      #expect(failureEntry.metadata["client"] != nil)
    }

    @Test("Explicit logger merges component metadata and records structured bind errors")
    func explicitLoggerStructuredMetadataAndBindError() async throws {
      let explicitHandler = CapturingLogHandler()
      var explicitLogger = Logger(label: "serena.test.explicit") { _ in explicitHandler }
      explicitLogger.logLevel = .debug
      explicitLogger[metadataKey: "caller.tag"] = "explicit"

      let rejectedServer = InspectorServer(
        transport: .loopbackTCP(host: "0.0.0.0", port: 0),
        target: LoggingProbeTarget(),
        logger: explicitLogger
      )
      do {
        try await rejectedServer.run()
        Issue.record("Expected nonLoopbackHostRejected")
      } catch let error as InspectorServerError {
        #expect(error == .nonLoopbackHostRejected(host: "0.0.0.0"))
      }

      let bindEntries = explicitHandler.snapshot()
      let bindErrorEntry = try #require(
        bindEntries.first { $0.level == .error && $0.message == "Serena inspector failed to bind" }
      )
      #expect(bindErrorEntry.errorDescription?.contains("nonLoopbackHostRejected") == true)
      #expect(bindErrorEntry.metadata["caller.tag"] == "explicit")
      #expect(bindErrorEntry.metadata["serena.component"] == "inspector")
      #expect(bindErrorEntry.metadata["transport"] == "tcp://0.0.0.0:0")

      let outerHandler = CapturingLogHandler()
      let liveServer = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: LoggingProbeTarget(),
        logger: explicitLogger
      )
      let boundAddress: SocketAddress = try await withLogger(
        logLevel: .debug,
        handler: outerHandler
      ) { _ in
        let group = ServiceGroup(services: [liveServer], logger: makeNoOpLogger())
        let groupTask = Task { try await group.run() }
        let address = try await liveServer.waitUntilListening()
        await group.triggerGracefulShutdown()
        try await groupTask.value
        return address
      }

      #expect(outerHandler.snapshot().isEmpty)
      let listening = try #require(
        explicitHandler.snapshot().first {
          $0.level == .info && $0.message == "Serena inspector listening"
        }
      )
      #expect(listening.metadata["caller.tag"] == "explicit")
      #expect(listening.metadata["serena.component"] == "inspector")
      #expect(listening.metadata["transport"] == "tcp://127.0.0.1:0")
      #expect(listening.metadata["address"] == .string("\(boundAddress)"))
    }
  }
#endif
