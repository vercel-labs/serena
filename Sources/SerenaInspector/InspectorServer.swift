public import Logging
public import NIOCore
private import SerenaCore
public import ServiceLifecycle

#if canImport(NIOPosix)
  public import NIOPosix
#endif

/// Embedded `SwiftNIO` + `ServiceLifecycle` live JSON-RPC 2.0 inspector server supporting Unix
/// Domain Sockets and loopback TCP with bounded line framing, structured cancellation, and
/// restartable lifecycle management.
public final class InspectorServer: Service, Sendable {
  /// Default per-line frame cap (4 MiB) to prevent unbounded memory growth.
  public static let defaultMaxLineBytes: Int = 4_194_304

  public let transport: InspectorTransport
  package let maxLineBytes: Int

  private let target: any InspectorTarget
  #if canImport(NIOPosix)
    private let eventLoopGroup: any EventLoopGroup
  #endif
  private let configuredLogger: Logger?
  internal let lifecycle = InspectorServerLifecycle()

  #if canImport(NIOPosix)
    public init(
      transport: InspectorTransport,
      target: any InspectorTarget,
      eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
      maxLineBytes: Int? = nil,
      logger: Logger? = nil
    ) {
      self.transport = transport
      self.target = target
      self.eventLoopGroup = eventLoopGroup
      self.maxLineBytes = max(maxLineBytes ?? Self.defaultMaxLineBytes, 1_024)
      self.configuredLogger = logger
    }
  #else
    public init(
      transport: InspectorTransport,
      target: any InspectorTarget,
      eventLoopGroup: (any EventLoopGroup)? = nil,
      maxLineBytes: Int? = nil,
      logger: Logger? = nil
    ) {
      _ = eventLoopGroup
      self.transport = transport
      self.target = target
      self.maxLineBytes = max(maxLineBytes ?? Self.defaultMaxLineBytes, 1_024)
      self.configuredLogger = logger
    }
  #endif

  /// Current `InspectorServerMachine` lifecycle state.
  package var lifecycleState: InspectorServerMachine.State {
    lifecycle.lifecycleState
  }

  /// Bound listening address while `run()` is actively listening, or `nil` before bind/after stop.
  public var boundAddress: SocketAddress? {
    lifecycle.boundAddress
  }

  /// Bound TCP port while `run()` is actively listening on loopback TCP, or `nil` otherwise.
  public var boundPort: Int? {
    boundAddress?.port
  }

  /// Suspends until the server has bound its listening socket, respecting task cancellation.
  public func waitUntilListening() async throws -> SocketAddress {
    try await lifecycle.waitUntilListening()
  }

  /// Runs one inspector accept loop until graceful shutdown or task cancellation.
  /// An overlapping call throws `InspectorServerError.alreadyRunning` without disturbing the owner.
  public func run() async throws {
    try await runWithScopedLogger { baseLogger in
      let attempt = try lifecycle.start()
      if Task.isCancelled {
        let error = InspectorServerError.stoppedBeforeBind
        lifecycle.publishBindFailure(error, attempt: attempt)
        throw error
      }
      if Task.isShuttingDownGracefully {
        lifecycle.finishShutdown(attempt: attempt, boundTransport: nil)
        return
      }

      let serverChannel: NIOAsyncChannel<AcceptedClient, Never>
      do {
        serverChannel = try await bindServerChannel(attempt: attempt)
      } catch {
        baseLogger.error("Serena inspector failed to bind", error: error)
        lifecycle.publishBindFailure(error, attempt: attempt)
        throw error
      }

      let channel = serverChannel.channel
      if Task.isShuttingDownGracefully && !Task.isCancelled {
        try? await channel.close().get()
        lifecycle.finishShutdown(attempt: attempt, boundTransport: transport)
        return
      }
      guard !Task.isCancelled, let localAddress = channel.localAddress else {
        let error: InspectorServerError =
          Task.isCancelled ? .stoppedBeforeBind : .missingBoundAddress
        try? await channel.close().get()
        lifecycle.publishBindFailure(error, attempt: attempt, boundTransport: transport)
        throw error
      }
      guard lifecycle.publishBoundAddress(localAddress, attempt: attempt) else {
        try? await channel.close().get()
        return
      }
      defer { lifecycle.finishShutdown(attempt: attempt, boundTransport: transport) }

      try await withLogger(mergingMetadata: ["address": "\(localAddress)"]) { listeningLogger in
        listeningLogger.info("Serena inspector listening")
        try await serveUntilShutdown(
          serverChannel: serverChannel, attempt: attempt, logger: listeningLogger
        )
        listeningLogger.debug("Serena inspector stopped")
      }
    }
  }
}

extension InspectorServer {
  private func runWithScopedLogger(
    _ operation: (Logger) async throws -> Void
  ) async throws {
    let baseMetadata: Logger.Metadata = [
      "serena.component": "inspector",
      "transport": "\(transport)",
    ]
    if var explicit = configuredLogger {
      for (key, value) in baseMetadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { scoped in
        try await operation(scoped)
      }
    } else {
      try await withLogger(mergingMetadata: baseMetadata) { scoped in
        try await operation(scoped)
      }
    }
  }

  /// The accept stream can drop buffered clients on cancellation. Never buffer a live async
  /// writer: NIO finishes the `Never` writer on creation, and we await each response flush.
  private struct AcceptedClient: Sendable {
    let id: UInt64
    let connection: NIOAsyncChannel<String, Never>
  }

  private func bindServerChannel(
    attempt: Attempt
  ) async throws -> NIOAsyncChannel<AcceptedClient, Never> {
    if case .loopbackTCP(let host, _) = transport, !Self.isLoopbackHost(host) {
      throw InspectorServerError.nonLoopbackHostRejected(host: host)
    }

    #if canImport(NIOPosix)
      let lineCap = maxLineBytes
      var bootstrap = ServerBootstrap(group: eventLoopGroup)
        .serverChannelOption(.backlog, value: 128)
        .childChannelOption(.maxMessagesPerRead, value: 16)

      if case .loopbackTCP = transport {
        bootstrap =
          bootstrap
          .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
          .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
      }

      let childInitializer: @Sendable (any Channel) -> EventLoopFuture<AcceptedClient> = {
        [lifecycle] channel in
        channel.eventLoop.makeCompletedFuture {
          do {
            try channel.pipeline.syncOperations.addHandler(
              ByteToMessageHandler(LineFramingDecoder(maxLineBytes: lineCap))
            )
            try channel.pipeline.syncOperations.addHandler(
              MessageToByteHandler(LineFramingEncoder())
            )
            let connection = try NIOAsyncChannel<String, Never>(
              wrappingChannelSynchronously: channel
            )
            guard let id = lifecycle.register(channel, attempt: attempt) else {
              throw CancellationError()
            }
            return AcceptedClient(id: id, connection: connection)
          } catch {
            channel.close(promise: nil)
            throw error
          }
        }
      }

      switch transport {
      case .unixDomainSocket(let path):
        try POSIXSocketSupport.removeStaleSocketIfSafe(at: path)
        return try await bootstrap.bind(
          unixDomainSocketPath: path,
          cleanupExistingSocketFile: false,
          childChannelInitializer: childInitializer
        )
      case .loopbackTCP(let host, let port):
        return try await bootstrap.bind(
          host: Self.normalizeLoopbackHost(host),
          port: port,
          childChannelInitializer: childInitializer
        )
      }
    #else
      _ = attempt
      throw InspectorTransportUnavailableError(operation: "InspectorServer.run")
    #endif
  }

  private func serveUntilShutdown(
    serverChannel: NIOAsyncChannel<AcceptedClient, Never>,
    attempt: Attempt,
    logger: Logger
  ) async throws {
    let listeningChannel = serverChannel.channel
    try await cancelWhenGracefulShutdown {
      try await withTaskCancellationHandler {
        try await serverChannel.executeThenClose { inbound in
          await withDiscardingTaskGroup { group in
            defer {
              self.lifecycle.beginShutdown(attempt: attempt)
              group.cancelAll()
            }
            do {
              for try await client in inbound {
                let added = group.addTaskUnlessCancelled {
                  await self.serveClient(client, attempt: attempt)
                }
                if !added { break }
              }
            } catch is CancellationError {
              logger.debug("Serena inspector accept loop cancelled")
            } catch {
              logger.debug("Serena inspector accept loop exited", error: error)
            }
          }
        }
      } onCancel: {
        listeningChannel.close(promise: nil)
        self.lifecycle.beginShutdown(attempt: attempt)
      }
    }
  }

  private func serveClient(_ client: AcceptedClient, attempt: Attempt) async {
    let rawChannel = client.connection.channel
    defer { lifecycle.unregister(rawChannel, attempt: attempt) }

    let clientLabel = Self.describeClient(channel: rawChannel, id: client.id)
    await withLogger(mergingMetadata: ["client": "\(clientLabel)"]) { clientLogger in
      do {
        try await withTaskCancellationHandler {
          try await client.connection.executeThenClose { inbound in
            for try await line in inbound {
              if Task.isCancelled {
                break
              }
              let trimmed = line.trimmingASCIIWhitespace()
              if trimmed.isEmpty {
                continue
              }
              let response = await self.processRequestLine(trimmed)
              if Task.isCancelled {
                break
              }
              if let response {
                try await rawChannel.writeAndFlush(response.encode())
              }
            }
          }
        } onCancel: {
          rawChannel.close(promise: nil)
        }
      } catch is CancellationError {
        clientLogger.debug("Serena inspector client cancelled")
      } catch {
        clientLogger.debug("Serena inspector client disconnected", error: error)
      }
    }
  }

  private func processRequestLine(_ line: String) async -> JSONRPCResponse? {
    switch JSONRPCRequest.parse(line) {
    case .failure(let failure):
      Logger.current.debug(
        "Serena inspector rejected malformed JSON-RPC request",
        error: failure.error
      )
      return .failure(id: failure.id, error: failure.error)
    case .success(let request):
      return await withLogger(mergingMetadata: ["method": "\(request.method)"]) { logger in
        do {
          let result = try await target.handle(method: request.method, params: request.params)
          guard let id = request.id else { return nil }
          return .success(id: id, result: result)
        } catch is CancellationError where Task.isCancelled {
          logger.debug("Serena inspector request cancelled")
          return nil
        } catch let rpcError as JSONRPCError {
          logger.debug("Serena inspector RPC error", error: rpcError)
          guard let id = request.id else { return nil }
          return .failure(id: id, error: rpcError)
        } catch {
          logger.warning("Serena inspector request failed", error: error)
          guard let id = request.id else { return nil }
          return .failure(id: id, error: .makeInternalError(String(describing: error)))
        }
      }
    }
  }

  private static func describeClient(channel: any Channel, id: UInt64) -> String {
    if let remote = channel.remoteAddress {
      if let ip = remote.ipAddress, let port = remote.port {
        return "\(ip):\(port)"
      }
      if let path = remote.pathname, !path.isEmpty {
        return path
      }
    }
    return "client-\(id)"
  }
}
