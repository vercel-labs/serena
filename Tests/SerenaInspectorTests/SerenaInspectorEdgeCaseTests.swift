import Logging
import NIOCore
import SerenaCore
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaInspector

#if canImport(NIOPosix)
  import NIOPosix
  import ServiceLifecycle
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

private struct EdgeCaseView: View {
  var body: some View {
    VStack(spacing: 8) {
      Text("Edge Cases").id("edge-title")
      Button("Tap") {}.id("edge-button")
    }
    .padding(12)
  }
}

private struct HangingInspectorTarget: InspectorTarget {
  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    if method == "hang" {
      try await Task.sleep(for: .seconds(60))
    }
    return .object(["ok": .bool(true)])
  }
}

@safe
private enum EdgeCaseFS {
  static func uniquePath(_ prefix: String) -> String {
    let pid: Int32
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      pid = Int32(getpid())
    #else
      pid = 0
    #endif
    let suffix = UInt32.random(in: 100_000...999_999)
    return "/tmp/serena-edge-\(prefix)-\(pid)-\(suffix)"
  }

  static func writeRegularFile(at path: String, content: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = path.withCString { pointer in
        unsafe open(pointer, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o600))
      }
      guard fd >= 0 else { return false }
      defer { _ = close(fd) }
      let bytes = Array(content.utf8)
      return bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return true }
        return unsafe write(fd, base, raw.count) == raw.count
      }
    #else
      return false
    #endif
  }

  static func createSymlink(at linkPath: String, target: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return target.withCString { targetPtr in
        linkPath.withCString { linkPtr in
          unsafe symlink(targetPtr, linkPtr) == 0
        }
      }
    #else
      return false
    #endif
  }

  static func lstatExists(_ path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var st = stat()
      return path.withCString { pointer in
        unsafe lstat(pointer, &st) == 0
      }
    #else
      return false
    #endif
  }

  static func unlinkPath(_ path: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { pointer in
        unsafe unlink(pointer)
      }
    #endif
  }
}

@Suite("SerenaInspector Security, Lifecycle, & Protocol Edge Cases")
struct SerenaInspectorEdgeCaseTests {
  init() { ensureTestGPUBackendRegistered() }
  #if canImport(NIOPosix) && !os(Windows)
    @Test("UDS server rejects regular files and symlinks via lstat/S_IFSOCK and leaves them intact")
    func udsRejectsRegularFileAndSymlink() async throws {
      let regularPath = EdgeCaseFS.uniquePath("regular")
      let linkPath = EdgeCaseFS.uniquePath("symlink")
      defer {
        EdgeCaseFS.unlinkPath(linkPath)
        EdgeCaseFS.unlinkPath(regularPath)
      }

      #expect(EdgeCaseFS.writeRegularFile(at: regularPath, content: "keep-me"))
      #expect(EdgeCaseFS.createSymlink(at: linkPath, target: regularPath))

      let target = HangingInspectorTarget()
      let regularServer = InspectorServer(
        transport: .unixDomainSocket(path: regularPath),
        target: target,
        logger: Logger(label: "serena.test.uds.regular")
      )
      do {
        try await regularServer.run()
        Issue.record("Expected unixSocketPathNotASocket for regular file")
      } catch let error as InspectorServerError {
        #expect(error == .unixSocketPathNotASocket(path: regularPath))
      }
      #expect(EdgeCaseFS.lstatExists(regularPath))

      let symlinkServer = InspectorServer(
        transport: .unixDomainSocket(path: linkPath),
        target: target,
        logger: Logger(label: "serena.test.uds.symlink")
      )
      do {
        try await symlinkServer.run()
        Issue.record("Expected unixSocketPathNotASocket for symlink")
      } catch let error as InspectorServerError {
        #expect(error == .unixSocketPathNotASocket(path: linkPath))
      }
      #expect(EdgeCaseFS.lstatExists(linkPath))
      #expect(EdgeCaseFS.lstatExists(regularPath))
    }
  #endif

  @Test("Loopback TCP transport rejects non-loopback hosts before binding")
  func rejectsNonLoopbackTCPHosts() async throws {
    #expect(InspectorServer.isLoopbackHost("127.0.0.1"))
    #expect(InspectorServer.isLoopbackHost("127.0.0.2"))
    #expect(InspectorServer.isLoopbackHost("localhost"))
    #expect(InspectorServer.isLoopbackHost("LOCALHOST"))
    #expect(InspectorServer.isLoopbackHost("::1"))
    #expect(!InspectorServer.isLoopbackHost("0.0.0.0"))
    #expect(!InspectorServer.isLoopbackHost("::"))
    #expect(!InspectorServer.isLoopbackHost("192.168.1.10"))
    #expect(!InspectorServer.isLoopbackHost("127.evil.com"))
    #expect(!InspectorServer.isLoopbackHost("127.0.0.256"))

    let server = InspectorServer(
      transport: .loopbackTCP(host: "0.0.0.0", port: 0),
      target: HangingInspectorTarget(),
      logger: Logger(label: "serena.test.non-loopback")
    )
    do {
      try await server.run()
      Issue.record("Expected nonLoopbackHostRejected")
    } catch let error as InspectorServerError {
      #expect(error == .nonLoopbackHostRejected(host: "0.0.0.0"))
    }
  }

  @Test("Server waitUntilListening cancellation, pre-cancelled run(), and post-shutdown clearing")
  func serverLifecycleAndCancellation() async throws {
    let unstarted = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0),
      target: HangingInspectorTarget(),
      logger: Logger(label: "serena.test.unstarted")
    )
    let waitTask = Task { try await unstarted.waitUntilListening() }
    await Task.yield()
    waitTask.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await waitTask.value
    }

    let cancelledRunServer = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0),
      target: HangingInspectorTarget(),
      logger: Logger(label: "serena.test.cancelled-run")
    )
    let preCancelledTask = Task {
      try? await Task.sleep(for: .milliseconds(20))
      try await cancelledRunServer.run()
    }
    preCancelledTask.cancel()
    do {
      try await preCancelledTask.value
      Issue.record("Expected stoppedBeforeBind")
    } catch let error as InspectorServerError {
      #expect(error == .stoppedBeforeBind)
    }

    #if canImport(NIOPosix)
      let liveServer = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: HangingInspectorTarget(),
        logger: Logger(label: "serena.test.clear-bound")
      )
      let group = ServiceGroup(services: [liveServer], logger: Logger(label: "serena.test.group"))
      let groupTask = Task { try await group.run() }
      _ = try await liveServer.waitUntilListening()
      #expect(liveServer.boundAddress != nil)
      #expect(liveServer.boundPort != nil)

      await group.triggerGracefulShutdown()
      try await groupTask.value
      #expect(liveServer.boundAddress == nil)
      #expect(liveServer.boundPort == nil)
    #endif
  }

  #if canImport(NIOPosix)
    @Test("InspectorClient handles server EOF, call cancellation, and CR/LF injection safely")
    func clientDisconnectCancellationAndNewlineGuard() async throws {
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: HangingInspectorTarget(),
        logger: Logger(label: "serena.test.client-edge")
      )
      let group = ServiceGroup(services: [server], logger: Logger(label: "serena.test.client-grp"))
      let groupTask = Task { try await group.run() }
      _ = try await server.waitUntilListening()
      let port = try #require(server.boundPort)
      let transport = InspectorTransport.loopbackTCP(host: "127.0.0.1", port: port)

      let client = try await InspectorClient.connect(to: transport)
      await #expect(throws: InspectorFramingError.embeddedNewline) {
        _ = try await client.sendRawLine("{\"jsonrpc\":\"2.0\"}\n{\"jsonrpc\":\"2.0\"}")
      }
      await #expect(throws: InspectorFramingError.embeddedNewline) {
        _ = try await client.sendRawLine("{\"jsonrpc\":\"2.0\"}\r")
      }

      let hangingCall = Task {
        try await client.call(method: "hang")
      }
      try await Task.sleep(for: .milliseconds(30))
      hangingCall.cancel()
      await #expect(throws: CancellationError.self) {
        _ = try await hangingCall.value
      }
      await client.close()

      let eofClient = try await InspectorClient.connect(to: transport)
      let okReply = try await eofClient.call(method: "ok")
      #expect(okReply["ok"] == .bool(true))

      await group.triggerGracefulShutdown()
      try await groupTask.value

      await #expect(throws: (any Error).self) {
        _ = try await eofClient.call(method: "ok")
      }
      await eofClient.close()
    }
  #endif

  @Test("Client checks response ID before error and JSONRPCResponse rejects result+error together")
  func responseIDOrderAndMutualExclusivity() async throws {
    do {
      let both =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":true,"
        + "\"error\":{\"code\":-32600,\"message\":\"x\"}}"
      _ = try JSONRPCResponse.parse(both)
      Issue.record("Expected invalidRequest when both result and error are present")
    } catch {
      #expect(error.code == JSONRPCError.invalidRequest)
    }

    #if canImport(NIOPosix)
      let rawServer = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .bind(host: "127.0.0.1", port: 0) { channel in
          channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(
              ByteToMessageHandler(LineFramingDecoder(maxLineBytes: 4_096))
            )
            try channel.pipeline.syncOperations.addHandler(
              MessageToByteHandler(LineFramingEncoder())
            )
            return try NIOAsyncChannel<String, String>(wrappingChannelSynchronously: channel)
          }
        }
      let port = try #require(rawServer.channel.localAddress?.port)

      let responderTask = Task {
        try await rawServer.executeThenClose { inbound in
          var iterator = inbound.makeAsyncIterator()
          if let peer = try await iterator.next() {
            try await peer.executeThenClose { peerIn, peerOut in
              var lineIter = peerIn.makeAsyncIterator()
              if (try await lineIter.next()) != nil {
                let mismatchedError =
                  "{\"jsonrpc\":\"2.0\",\"id\":999,"
                  + "\"error\":{\"code\":-32603,\"message\":\"wrong id\"}}"
                try await peerOut.write(mismatchedError)
              }
            }
          }
        }
      }

      let client = try await InspectorClient.connect(
        to: .loopbackTCP(host: "127.0.0.1", port: port)
      )
      do {
        _ = try await client.call(method: "inspector.ping")
        Issue.record("Expected unexpectedResponseID before JSONRPCError")
      } catch let error as InspectorClientError {
        #expect(error == .unexpectedResponseID(expected: .int(1), received: .int(999)))
      }
      await client.close()
      try await responderTask.value
    #endif
  }
}

extension SerenaInspectorEdgeCaseTests {
  @Test("AppHostInspectorAdapter strict validation, -32601 precedence, and null motion params")
  func adapterStrictValidationAndPrecedence() async throws {
    let adapter = await makeEdgeAdapter()

    await expectRPCError(code: JSONRPCError.methodNotFound) {
      _ = try await adapter.handle(method: "does.not.exist", params: .array([.int(1)]))
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(method: "layout.explain", params: .object(["nodeID": .int(-1)]))
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "pick.pixel",
        params: .object(["x": .double(1e300), "y": .double(10)])
      )
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "pick.pixel",
        params: .object(["x": .double(-5), "y": .double(10)])
      )
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "input.dispatch",
        params: .object([
          "kind": .string("click"),
          "x": .double(10),
          "y": .double(10),
          "button": .int(123),
        ])
      )
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "input.dispatch",
        params: .object([
          "kind": .string("click"),
          "x": .double(10),
          "y": .double(10),
          "clickCount": .int(0),
        ])
      )
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "input.dispatch",
        params: .object(["kind": .string("key"), "code": .int(42)])
      )
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "action.invoke",
        params: .object([
          "key": .string("edge-button"),
          "action": .string("press"),
          "value": .int(99),
        ])
      )
    }

    let motion = try await adapter.handle(
      method: "motion.inspect",
      params: .object(["key": .null, "nodeID": .null])
    )
    #expect(motion["node"] == nil)
    #expect(motion["renderedFrameCount"] == .int(1))
  }

  @Test("Non-finite in-process parameters cannot become optional defaults or mutate the host")
  func nonFiniteRequestParameters() async throws {
    let adapter = await makeEdgeAdapter()
    let before = try await adapter.handle(method: "inspector.ping", params: nil)
    for value in [Double.nan, .infinity, -.infinity] {
      for (method, key) in [
        ("capture.strip", "stepSeconds"), ("capture.strip", "frameCount"),
        ("a11y.audit", "minTargetSize"), ("perf.metrics", "recentLimit"),
        ("tree.dump", "includeBounds"), ("capture.png", "flush"),
      ] {
        await expectRPCError(code: JSONRPCError.invalidParams) {
          _ = try await adapter.handle(method: method, params: .object([key: .double(value)]))
        }
      }
    }
    await expectRPCError(code: JSONRPCError.invalidParams) {
      _ = try await adapter.handle(
        method: "tree.dump", params: .object(["nested": .array([.object(["x": .double(.nan)])])])
      )
    }
    let after = try await adapter.handle(method: "inspector.ping", params: nil)
    #expect(after["frameCount"] == before["frameCount"])
    let explicitNull = try await adapter.handle(
      method: "a11y.audit", params: .object(["minTargetSize": .null])
    )
    let omitted = try await adapter.handle(method: "a11y.audit", params: nil)
    #expect(explicitNull == omitted)
  }

  @Test("LineFramingDecoder handles byte-by-byte trickle + CRLF and encoder rejects CR/LF")
  func lineFramingIncrementalAndEncoderGuard() async throws {
    var outBuf = ByteBuffer()
    let encoder = LineFramingEncoder()
    #expect(throws: InspectorFramingError.embeddedNewline) {
      try encoder.encode(data: "line1\nline2", out: &outBuf)
    }
    #expect(throws: InspectorFramingError.embeddedNewline) {
      try encoder.encode(data: "line1\rline2", out: &outBuf)
    }

    #if canImport(NIOPosix)
      let server = InspectorServer(
        transport: .loopbackTCP(host: "127.0.0.1", port: 0),
        target: HangingInspectorTarget(),
        logger: Logger(label: "serena.test.trickle")
      )
      let group = ServiceGroup(services: [server], logger: Logger(label: "serena.test.trickle-grp"))
      let groupTask = Task { try await group.run() }
      _ = try await server.waitUntilListening()
      let port = try #require(server.boundPort)

      let rawChannel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connect(host: "127.0.0.1", port: port) { channel in
          channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(
              ByteToMessageHandler(LineFramingDecoder(maxLineBytes: 4_096))
            )
            return try NIOAsyncChannel<String, ByteBuffer>(wrappingChannelSynchronously: channel)
          }
        }

      let firstReq = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ok\"}\r\n"
      let secondReq = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ok\"}\n"
      let replies: [String] = try await rawChannel.executeThenClose { inbound, outbound in
        for byte in Array((firstReq + secondReq).utf8) {
          var chunk = rawChannel.channel.allocator.buffer(capacity: 1)
          chunk.writeInteger(byte)
          try await outbound.write(chunk)
        }
        var received: [String] = []
        var iter = inbound.makeAsyncIterator()
        if let r1 = try await iter.next() { received.append(r1) }
        if let r2 = try await iter.next() { received.append(r2) }
        return received
      }

      #expect(replies.count == 2)
      #expect(try JSONRPCResponse.parse(replies[0]).id == .int(1))
      #expect(try JSONRPCResponse.parse(replies[1]).id == .int(2))

      await group.triggerGracefulShutdown()
      try await groupTask.value
    #endif
  }

  @Test(
    "InspectorAdapterCodec.roundLayoutFloat sanitizes non-finite values and rounds to 3 decimals"
  )
  func encodeRectSanitizesNonFiniteAndRounds() {
    for raw: Float in [.nan, .infinity, -.infinity, -0.0, -0.0001] {
      let val = InspectorAdapterCodec.roundLayoutFloat(raw)
      #expect(val == 0.0 && val.sign == .plus)
    }
    #expect(InspectorAdapterCodec.roundLayoutFloat(12.3456) == 12.346)
    #expect(InspectorAdapterCodec.roundLayoutFloat(100.1254) == 100.125)
    #expect(InspectorAdapterCodec.roundLayoutFloat(42.9999) == 43.0)
  }
}

extension SerenaInspectorEdgeCaseTests {
  @AppActor
  private func makeEdgeAdapter() async -> AppHostInspectorAdapter<EdgeCaseView> {
    let host = await SerenaAppHost.start(root: EdgeCaseView(), width: 320, height: 240)
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try? await adapter.commitAndRender(at: 0.0, recordTrace: false)
    return adapter
  }

  private func expectRPCError(
    code expectedCode: Int64,
    _ operation: () async throws -> Void
  ) async {
    do {
      try await operation()
      Issue.record("Expected JSONRPCError(\(expectedCode))")
    } catch let error as JSONRPCError {
      #expect(error.code == expectedCode)
    } catch {
      Issue.record("Unexpected error type: \(error)")
    }
  }
}
