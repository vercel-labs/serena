private import SerenaInspector

#if !os(Windows) && !os(WASI) && canImport(NIOPosix)
  private import NIOCore
  private import NIOPosix
  private import Synchronization
  private import SystemPackage
  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #elseif canImport(Android)
    private import Android
  #endif
#endif

/// Amortized O(N) newline-delimited UTF-8 line framer delegating to
/// `SerenaInspector.BoundedLineFramer`.
package struct MCPStdioLineBuffer: Sendable {
  /// Default per-line frame cap (4 MiB) matching `SerenaInspector`.
  package static let defaultMaxLineBytes: Int = BoundedLineFramer.defaultMaxLineBytes

  package var maxLineBytes: Int { framer.maxLineBytes }
  private var framer: BoundedLineFramer

  package init(maxLineBytes: Int = defaultMaxLineBytes) {
    self.framer = BoundedLineFramer(maxLineBytes: maxLineBytes)
  }

  /// Appends incoming `bytes`, returning all completed UTF-8 lines (stripping a trailing `\r`).
  package mutating func append(_ bytes: [UInt8]) throws(PackageError) -> [String] {
    do {
      return try framer.append(bytes)
    } catch {
      throw Self.mapFramingError(error)
    }
  }

  /// Flushes any trailing unterminated bytes at EOF as a final validated UTF-8 line.
  package mutating func finish() throws(PackageError) -> String? {
    do {
      return try framer.finish()
    } catch {
      throw Self.mapFramingError(error)
    }
  }

  private static func mapFramingError(_ error: InspectorFramingError) -> PackageError {
    switch error {
    case .lineTooLong(let limit):
      return .invalidConfiguration("MCP stdio input line exceeded \(limit) bytes")
    case .invalidUTF8:
      return .fileOperationFailed(operation: "read", path: "stdin", reason: "invalid UTF-8")
    case .embeddedNewline:
      return .invalidConfiguration("MCP stdio frame contains embedded newline")
    }
  }
}

/// Cross-platform async stdio driver for `MCPServerBridge` backed by `NIOPipeBootstrap` on POSIX
/// and `CancelSynchronousIo`-managed pipe I/O on Windows.
@safe
internal enum MCPStdioSession {
  internal static func run(
    maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes,
    handleLine: @Sendable (String) async -> String?
  ) async throws {
    #if os(Windows)
      try await Self.runWindows(maxLineBytes: maxLineBytes, handleLine: handleLine)
    #elseif !os(WASI) && canImport(NIOPosix)
      try await Self.run(
        inputFD: STDIN_FILENO,
        outputFD: STDOUT_FILENO,
        maxLineBytes: maxLineBytes,
        handleLine: handleLine
      )
    #else
      _ = (maxLineBytes, handleLine)
      throw PackageError.invalidConfiguration("MCP stdio transport is unavailable on this platform")
    #endif
  }

  /// A pull loop for blocking OS reads performed by workers. Never start the next read while
  /// a handler or its reply is outstanding. The only read-ahead is the current chunk.
  static func pumpChunks(
    maxLineBytes: Int,
    readChunk: () async throws -> [UInt8],
    process: (String) async throws -> Void
  ) async throws {
    var framer = MCPStdioLineBuffer(maxLineBytes: maxLineBytes)
    while !Task.isCancelled {
      let chunk = try await readChunk()
      if chunk.isEmpty {
        if !Task.isCancelled, let tail = try framer.finish() { try await process(tail) }
        return
      }
      for line in try framer.append(chunk) {
        if Task.isCancelled { return }
        try await process(line)
      }
    }
  }

  #if !os(Windows) && !os(WASI) && canImport(NIOPosix)
    /// NIO sets O_NONBLOCK on the shared open file description. Retain an independent
    /// reference for restoration, never the caller's potentially reused descriptor number.
    private final class Descriptor: Sendable {
      let fd: Int32
      let pipeFD: Int32?
      private let nonblocking: Int32
      #if canImport(Darwin)
        private let noSigPipe: Int32
      #endif
      private let transferred = Mutex(false)

      init(duplicating original: Int32, path: String) throws(PackageError) {
        fd = fcntl(original, F_DUPFD_CLOEXEC, 3)
        guard fd >= 0 else {
          throw .fileOperationFailed(operation: "dup", path: path, reason: "errno \(errno)")
        }
        #if canImport(Darwin)
          noSigPipe = fcntl(fd, F_GETNOSIGPIPE, 0)
        #endif
        if MCPStdioSession.isPipeCompatibleDescriptor(fd) {
          let flags = fcntl(fd, F_GETFL, 0)
          let duplicate = flags < 0 ? -1 : fcntl(fd, F_DUPFD_CLOEXEC, 3)
          guard duplicate >= 0 else {
            let code = errno
            _ = close(fd)
            throw .fileOperationFailed(operation: "fcntl", path: path, reason: "errno \(code)")
          }
          pipeFD = duplicate
          nonblocking = flags & O_NONBLOCK
        } else {
          pipeFD = nil
          nonblocking = 0
        }
      }

      // After its initializer starts, the bootstrap owns cleanup even on registration failure.
      func transferToNIO() { transferred.withLock { $0 = true } }

      func finish() {
        defer { _ = close(fd) }
        guard let pipeFD else { return }
        if !transferred.withLock({ $0 }) { _ = close(pipeFD) }
        #if canImport(Darwin)
          if noSigPipe == 0 { _ = fcntl(fd, F_SETNOSIGPIPE, 0) }
        #endif
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0, flags & O_NONBLOCK != nonblocking {
          _ = fcntl(fd, F_SETFL, (flags & ~O_NONBLOCK) | nonblocking)
        }
      }
    }

    internal static func run(
      inputFD: Int32,
      outputFD: Int32,
      maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      let input = try Descriptor(duplicating: inputFD, path: "stdin")
      defer { input.finish() }
      let output = try Descriptor(duplicating: outputFD, path: "stdout")
      defer { output.finish() }
      do {
        try await runSession(
          input: input, output: output, maxLineBytes: maxLineBytes, handleLine: handleLine
        )
      } catch let error as ChannelError
        where error == .ioOnClosedChannel || error == .eof || error == .alreadyClosed
      {
        return
      } catch let error as IOError where error.errnoCode == EPIPE {
        return
      }
    }

    internal static func isPipeCompatibleDescriptor(_ fd: Int32) -> Bool {
      var info = stat()
      guard unsafe fstat(fd, &info) == 0 else { return false }
      switch info.st_mode & S_IFMT {
      case S_IFIFO, S_IFSOCK: return true
      case S_IFCHR: return isatty(fd) != 0
      default: return false
      }
    }

    private static func runSession(
      input: Descriptor,
      output: Descriptor,
      maxLineBytes: Int,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      let pipe: (any Channel)?
      if let pipeFD = output.pipeFD {
        pipe = try await NIOPipeBootstrap(group: MultiThreadedEventLoopGroup.singleton)
          .takingOwnershipOfDescriptor(output: pipeFD) { channel in
            output.transferToNIO()
            return channel.eventLoop.makeCompletedFuture {
              try channel.pipeline.syncOperations.addHandler(
                MessageToByteHandler(LineFramingEncoder())
              )
              return channel
            }
          }
      } else {
        pipe = nil
      }
      do {
        try await withTaskCancellationHandler {
          try await readInput(input, maxLineBytes: maxLineBytes) { line in
            guard let reply = await handleLine(line), !Task.isCancelled else { return }
            if let pipe {
              // Wait for the flush itself: EOF must not close over a queued final reply.
              try await pipe.writeAndFlush(reply)
            } else {
              try await writeFileLine(reply, to: output.fd)
            }
          }
        } onCancel: {
          pipe?.close(promise: nil)
        }
      } catch {
        try? await pipe?.close()
        throw error
      }
      try? await pipe?.close()
    }

    private static func readInput(
      _ input: Descriptor,
      maxLineBytes: Int,
      process: (String) async throws -> Void
    ) async throws {
      guard let pipeFD = input.pipeFD else {
        try await pumpChunks(maxLineBytes: maxLineBytes) {
          try await NIOThreadPool.singleton.runIfActive { try readPOSIXChunk(fd: input.fd) }
        } process: { line in
          try await process(line)
        }
        return
      }
      let channel = try await NIOPipeBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .takingOwnershipOfDescriptor(input: pipeFD) { raw in
          input.transferToNIO()
          return raw.eventLoop.makeCompletedFuture {
            try raw.pipeline.syncOperations.addHandler(
              ByteToMessageHandler(LineFramingDecoder(maxLineBytes: maxLineBytes))
            )
            return try NIOAsyncChannel<String, Never>(wrappingChannelSynchronously: raw)
          }
        }
      try await withTaskCancellationHandler {
        try await channel.executeThenClose { inbound in
          for try await line in inbound {
            if Task.isCancelled { return }
            try await process(line)
          }
        }
      } onCancel: {
        channel.channel.close(promise: nil)
      }
    }

    private static func readPOSIXChunk(fd: Int32) throws(PackageError) -> [UInt8] {
      var scratch = [UInt8](repeating: 0, count: 4_096)
      while true {
        let count: Int = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(fd, base, raw.count)
        }
        if count > 0 { return Array(scratch[0..<count]) }
        if count == 0 { return [] }
        if errno == EINTR { continue }
        throw .fileOperationFailed(operation: "read", path: "stdin", reason: "errno \(errno)")
      }
    }

    private static func writeFileLine(_ line: String, to fd: Int32) async throws {
      try await NIOThreadPool.singleton.runIfActive {
        do {
          try FileDescriptor(rawValue: fd).writeAll((line + "\n").utf8)
        } catch let error as Errno {
          if error == .brokenPipe { return }
          throw PackageError.fileOperationFailed(
            operation: "write", path: "stdout", reason: "errno \(error.rawValue)"
          )
        }
      }
    }
  #endif
}
