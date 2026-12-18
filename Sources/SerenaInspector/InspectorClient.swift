public import NIOCore
private import SerenaCore
private import Synchronization

#if canImport(NIOPosix)
  public import NIOPosix
#endif

/// Typed parse errors for loopback-only TCP endpoint strings (`PORT`, `127.0.0.1:PORT`,
/// `localhost:PORT`, `[::1]:PORT`).
package enum LoopbackTCPParseError: Error, Sendable, Equatable, CustomStringConvertible {
  case empty
  case invalidFormat(String)
  case nonLoopbackHost(String)
  case invalidPort(String, minPort: Int)

  package var description: String {
    switch self {
    case .empty:
      return "TCP endpoint value must not be empty"
    case .invalidFormat(let raw):
      return
        "Invalid TCP endpoint '\(raw)'; expected PORT, 127.0.0.1:PORT, localhost:PORT, "
        + "or [::1]:PORT"
    case .nonLoopbackHost(let host):
      return
        "Non-loopback TCP host '\(host)' is rejected; only 127.0.0.1, localhost, or ::1 allowed"
    case .invalidPort(let raw, let minPort):
      return "Invalid TCP port '\(raw)'; expected integer digits in \(minPort)...65535"
    }
  }
}

extension InspectorTransport {
  /// Parses and validates a loopback-only TCP endpoint (`PORT`, `127.0.0.1:PORT`, `localhost:PORT`,
  /// or `[::1]:PORT`), requiring strict ASCII digits for the port and rejecting non-loopback hosts.
  package static func parseLoopbackTCP(
    _ raw: String,
    allowZeroPort: Bool
  ) throws(LoopbackTCPParseError) -> (host: String, port: Int) {
    let minPort = allowZeroPort ? 0 : 1
    let trimmed = Self.trimASCIIWhitespace(raw)
    guard !trimmed.isEmpty else {
      throw .empty
    }
    let withoutScheme =
      trimmed.lowercased().hasPrefix("tcp://")
      ? String(trimmed.dropFirst("tcp://".count))
      : trimmed
    guard !withoutScheme.isEmpty else {
      throw .invalidFormat(raw)
    }

    if !withoutScheme.contains(":") {
      let port = try Self.parseStrictASCIIDigitPort(withoutScheme, minPort: minPort)
      return ("127.0.0.1", port)
    }

    let host: String
    let portText: String
    if withoutScheme.hasPrefix("[") {
      guard let closeBracket = withoutScheme.firstIndex(of: "]") else {
        throw .invalidFormat(raw)
      }
      let hostStart = withoutScheme.index(after: withoutScheme.startIndex)
      let innerHost = String(withoutScheme[hostStart..<closeBracket])
      let afterBracket = withoutScheme.index(after: closeBracket)
      guard afterBracket < withoutScheme.endIndex, withoutScheme[afterBracket] == ":" else {
        throw .invalidFormat(raw)
      }
      host = innerHost
      portText = String(withoutScheme[withoutScheme.index(after: afterBracket)...])
    } else {
      let parts = withoutScheme.split(separator: ":", omittingEmptySubsequences: false)
      guard parts.count == 2 else {
        throw .invalidFormat(raw)
      }
      host = String(parts[0])
      portText = String(parts[1])
    }

    guard !host.isEmpty else {
      throw .invalidFormat(raw)
    }
    guard InspectorServer.isLoopbackHost(host) else {
      throw .nonLoopbackHost(host)
    }
    let port = try Self.parseStrictASCIIDigitPort(portText, minPort: minPort)
    return (InspectorServer.normalizeLoopbackHost(host), port)
  }

  private static func parseStrictASCIIDigitPort(
    _ text: String,
    minPort: Int
  ) throws(LoopbackTCPParseError) -> Int {
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
      let port = Int(text),
      port >= minPort && port <= 65_535
    else {
      throw .invalidPort(text, minPort: minPort)
    }
    return port
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    var start = text.startIndex
    var end = text.endIndex
    while start < end && Self.isASCIIWS(text[start]) {
      start = text.index(after: start)
    }
    while end > start && Self.isASCIIWS(text[text.index(before: end)]) {
      end = text.index(before: end)
    }
    return String(text[start..<end])
  }

  private static func isASCIIWS(_ ch: Character) -> Bool {
    ch == " " || ch == "\t" || ch == "\r" || ch == "\n"
  }
}

/// Errors thrown by `InspectorClient` on transport closure or protocol violations.
public enum InspectorClientError: Error, Sendable, Equatable {
  /// The connection closed before the driver began writing this request.
  case connectionClosed
  /// A write started, but no reply confirms whether the server executed the request.
  case deliveryUnknown
  case unexpectedResponseID(expected: JSONRPCID, received: JSONRPCID)
}

/// Lightweight async `NIOPosix` JSON-RPC 2.0 client for talking to a live `InspectorServer` over
/// Unix Domain Sockets or loopback TCP.
public final class InspectorClient: Sendable {
  private struct PendingRequest: Sendable {
    let rawLine: String
    let continuation: CheckedContinuation<String, any Error>
  }

  private struct State: Sendable {
    var machine = StateMachineRunner<InspectorClientMachine>(initialState: .ready)
    var nextRequestID: Int64 = 1
    var pending: [Attempt: PendingRequest] = [:]

    // Snapshot the single possible write before the connection transition discards its token.
    mutating func drain(
      on event: InspectorClientMachine.Event,
      writeError: any Error = InspectorClientError.deliveryUnknown
    ) -> [(PendingRequest, any Error)]? {
      let prior = machine.state
      guard case .one = machine.send(event) else { return nil }
      defer { pending.removeAll() }
      return pending.map { attempt, request in
        let error =
          prior == .awaitingReply(attempt) ? writeError : InspectorClientError.connectionClosed
        return (request, error)
      }
    }
  }

  private final class StateBox: Sendable {
    let mutex = Mutex(State())
  }

  private let channel: any Channel
  private let requestContinuation: AsyncStream<Attempt>.Continuation
  private let driverTask: Task<Void, Never>
  private let stateBox: StateBox

  private init(asyncChannel: NIOAsyncChannel<String, String>) {
    self.channel = asyncChannel.channel
    let box = StateBox()
    self.stateBox = box
    let (stream, continuation) = AsyncStream.makeStream(of: Attempt.self)
    self.requestContinuation = continuation
    channel.closeFuture.whenComplete { _ in continuation.finish() }
    self.driverTask = Task {
      await Self.driveConnection(asyncChannel: asyncChannel, requests: stream, stateBox: box)
      continuation.finish()
    }
  }

  deinit {
    beginClose()
  }

  #if canImport(NIOPosix)
    /// Connects to a running `InspectorServer` at `transport`.
    public static func connect(
      to transport: InspectorTransport,
      eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
      maxLineBytes: Int = InspectorServer.defaultMaxLineBytes
    ) async throws -> InspectorClient {
      try Task.checkCancellation()
      let lineCap = max(maxLineBytes, 1_024)
      var bootstrap = ClientBootstrap(group: eventLoopGroup)
        .connectTimeout(.seconds(5))
      if case .loopbackTCP = transport {
        bootstrap = bootstrap.channelOption(.tcpOption(.tcp_nodelay), value: 1)
      }

      typealias ClientChannel = NIOAsyncChannel<String, String>
      let initializer: @Sendable (any Channel) -> EventLoopFuture<ClientChannel> = { channel in
        channel.eventLoop.makeCompletedFuture {
          try channel.pipeline.syncOperations.addHandler(
            ByteToMessageHandler(LineFramingDecoder(maxLineBytes: lineCap))
          )
          try channel.pipeline.syncOperations.addHandler(
            MessageToByteHandler(LineFramingEncoder())
          )
          return try ClientChannel(wrappingChannelSynchronously: channel)
        }
      }

      let asyncChannel: ClientChannel
      switch transport {
      case .unixDomainSocket(let path):
        asyncChannel = try await bootstrap.connect(
          unixDomainSocketPath: path,
          channelInitializer: initializer
        )
      case .loopbackTCP(let host, let port):
        guard InspectorServer.isLoopbackHost(host) else {
          throw InspectorServerError.nonLoopbackHostRejected(host: host)
        }
        asyncChannel = try await bootstrap.connect(
          host: InspectorServer.normalizeLoopbackHost(host),
          port: port,
          channelInitializer: initializer
        )
      }
      if Task.isCancelled {
        try? await asyncChannel.executeThenClose { _, _ in }
        throw CancellationError()
      }
      return InspectorClient(asyncChannel: asyncChannel)
    }
  #else
    /// Connects to a running `InspectorServer` at `transport`.
    public static func connect(
      to transport: InspectorTransport,
      eventLoopGroup: (any EventLoopGroup)? = nil,
      maxLineBytes: Int = InspectorServer.defaultMaxLineBytes
    ) async throws -> InspectorClient {
      try Task.checkCancellation()
      if case .loopbackTCP(let host, _) = transport, !InspectorServer.isLoopbackHost(host) {
        throw InspectorServerError.nonLoopbackHostRejected(host: host)
      }
      _ = (eventLoopGroup, maxLineBytes)
      throw InspectorTransportUnavailableError(operation: "InspectorClient.connect")
    }
  #endif

  /// Sends a JSON-RPC 2.0 request for `method` and returns its decoded `result` payload.
  public func call(method: String, params: JSONValue? = nil) async throws -> JSONValue {
    try Task.checkCancellation()
    try params?.validateRequestParameters()
    let requestID: Int64 = stateBox.mutex.withLock { current in
      let id = current.nextRequestID
      current.nextRequestID &+= 1
      return id
    }
    let expectedID = JSONRPCID.int(requestID)
    let request = JSONRPCRequest(id: expectedID, method: method, params: params)
    let replyLine = try await sendRawLine(request.encode())
    let response = try JSONRPCResponse.parse(replyLine)
    guard response.id == expectedID else {
      throw InspectorClientError.unexpectedResponseID(expected: expectedID, received: response.id)
    }
    if let error = response.error {
      throw error
    }
    return response.result ?? .null
  }

  /// Sends a single newline-free JSON-RPC line and awaits the server's raw response line.
  package func sendRawLine(_ line: String) async throws -> String {
    try Task.checkCancellation()
    if line.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) {
      throw InspectorFramingError.embeddedNewline
    }
    let attempt: Attempt = try stateBox.mutex.withLock { current in
      guard case .one(.enqueue(let token)) = current.machine.send(.reserve) else {
        throw InspectorClientError.connectionClosed
      }
      return token
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let error: (any Error)? = stateBox.mutex.withLock { current in
          if Task.isCancelled { return CancellationError() }
          guard current.machine.state.acceptsRequests else {
            return InspectorClientError.connectionClosed
          }
          current.pending[attempt] = PendingRequest(rawLine: line, continuation: continuation)
          return nil
        }
        if let error {
          continuation.resume(throwing: error)
        } else if case .terminated = requestContinuation.yield(attempt) {
          failRequest(attempt, error: InspectorClientError.connectionClosed)
        }
      }
    } onCancel: {
      self.failRequest(attempt, error: CancellationError())
    }
  }

  private func failRequest(_ attempt: Attempt, error: any Error) {
    let request = stateBox.mutex.withLock { $0.pending.removeValue(forKey: attempt) }
    request?.continuation.resume(throwing: error)
  }

  /// Closes the underlying connection and awaits full channel shutdown.
  public func close() async {
    beginClose()
    await driverTask.value
  }

  private func beginClose() {
    guard let pending = stateBox.mutex.withLock({ $0.drain(on: .close) }) else { return }
    requestContinuation.finish()
    channel.close(promise: nil)
    for (request, error) in pending { request.continuation.resume(throwing: error) }
  }

  private static func driveConnection(
    asyncChannel: NIOAsyncChannel<String, String>,
    requests: AsyncStream<Attempt>,
    stateBox: StateBox
  ) async {
    var terminalError: any Error = InspectorClientError.deliveryUnknown
    do {
      try await asyncChannel.executeThenClose { inbound, outbound in
        var inboundIterator = inbound.makeAsyncIterator()
        for await attempt in requests {
          guard asyncChannel.channel.isActive else { break }
          let line: String? = stateBox.mutex.withLock { current in
            guard let request = current.pending[attempt],
              current.machine.send(.send(attempt)) == .one(.write(attempt))
            else { return nil }
            return request.rawLine
          }
          guard let line else { continue }
          try await outbound.write(line)
          guard let reply = try await inboundIterator.next() else { break }
          let request: PendingRequest? = stateBox.mutex.withLock { current in
            guard current.machine.send(.reply(attempt)) == .one(.resolve(attempt)) else {
              return nil
            }
            return current.pending.removeValue(forKey: attempt)
          }
          request?.continuation.resume(returning: reply)
        }
      }
    } catch let error as ChannelError
      where error == .ioOnClosedChannel || error == .eof || error == .alreadyClosed
    {
      terminalError = InspectorClientError.deliveryUnknown
    } catch {
      terminalError = error
    }

    let pending = stateBox.mutex.withLock { $0.drain(on: .terminated, writeError: terminalError) }
    for (request, error) in pending ?? [] { request.continuation.resume(throwing: error) }
  }
}
