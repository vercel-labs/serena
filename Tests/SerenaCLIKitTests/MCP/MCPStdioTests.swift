import SerenaCore
import SerenaInspector
import Synchronization
import Testing

@testable import SerenaCLIKit

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

@Suite("MCP stdio framing, backpressure and cancellation", .timeLimit(.minutes(1)))
struct MCPStdioTests {
  @Test("MCP CLI service group accepts stdin EOF but propagates input failures")
  func stdioGroupCompletion() async throws {
    let failure = PackageError.fileOperationFailed(operation: "read", path: "stdin", reason: "test")
    for error in [nil, failure] {
      let (stream, input) = AsyncThrowingStream.makeStream(of: String.self)
      let replies = Mutex<[String]>([])
      let bridge = MCPServerBridge(
        transport: ReconnectingMCPInspectorTransport(socketPath: "unused.sock"),
        makeLineStream: { stream },
        writeLine: { line in replies.withLock { $0.append(line) } }
      )
      input.yield(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
      input.finish(throwing: error)
      if let error {
        await #expect(throws: error) { try await bridge.runStdioGroup() }
      } else {
        try await bridge.runStdioGroup()
      }
      let reply = try #require(replies.withLock { $0.first })
      #expect(try JSONRPCResponse.parse(reply).id == .int(1))
    }
  }

  @Test("Chunk reads wait for the whole preceding batch, without dropping pipelined requests")
  func pullBackpressure() async throws {
    var reads = 0
    var handled = 0
    try await MCPStdioSession.pumpChunks(maxLineBytes: 4) {
      #expect(handled == reads * 128)
      guard reads < 16 else { return [] }
      let base = reads * 128
      reads += 1
      return Array((base..<(base + 128)).map { "\($0)\n" }.joined().utf8)
    } process: { line in
      await Task.yield()
      #expect(line == String(handled))
      handled += 1
    }
    #expect(handled == 2_048)
  }

  @Test("Scanner survives compaction, split UTF-8 and CRLF, and validates the EOF tail")
  func scanner() throws {
    var framer = BoundedLineFramer(maxLineBytes: 4)
    let lines = try framer.append(Array(repeating: 10, count: 4_096) + [0xC3])
    #expect(lines.count == 4_096)
    #expect(try framer.append([0xA9, 0xC3, 0xA9, 13]).isEmpty)
    #expect(try framer.append([10, 13]) == ["éé"])
    #expect(try framer.finish() == "")
    #expect(try framer.finish() == nil)
    #expect(try framer.append([0xC3]).isEmpty)
    #expect(throws: InspectorFramingError.invalidUTF8) { try framer.finish() }
    #expect(throws: InspectorFramingError.lineTooLong(limit: 4)) {
      try framer.append(Array("1234\rx".utf8))
    }
  }

  #if !os(Windows) && !os(WASI)
    // Darwin updates unrelated F_GETFL bits on a successful pipe write.
    private func nonblockingFlag(_ fd: Int32) throws -> Int32 {
      let flags = fcntl(fd, F_GETFL, 0)
      try #require(flags >= 0)
      return flags & O_NONBLOCK
    }

    @Test(
      "Mixed directions deliver the EOF tail and restore the borrowed descriptors' flags",
      arguments: [false, true]
    )
    func mixedRoundTrip(nonblocking: Bool) async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-mixed-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let file = try RegressionFS.openPath("\(root)/lines", flags: O_RDWR | O_CREAT, mode: 0o600)
      defer { _ = close(file) }
      let input = try RegressionFS.makePipe()
      defer { _ = close(input.readFD) }
      if nonblocking { try #require(fcntl(input.readFD, F_SETFL, O_NONBLOCK) == 0) }
      let inputFlags = try nonblockingFlag(input.readFD)
      try RegressionFS.writeAll(Array("1234\r\nlast\n\r".utf8), to: input.writeFD)
      _ = close(input.writeFD)
      try await MCPStdioSession.run(inputFD: input.readFD, outputFD: file, maxLineBytes: 4) {
        "[\($0)]"
      }
      #expect(try nonblockingFlag(input.readFD) == inputFlags)
      try #require(lseek(file, 0, SEEK_SET) == 0)
      let output = try RegressionFS.makePipe()
      defer { _ = close(output.readFD) }
      if nonblocking { try #require(fcntl(output.writeFD, F_SETFL, O_NONBLOCK) == 0) }
      let outputFlags = try nonblockingFlag(output.writeFD)
      #if canImport(Darwin)
        let noSigPipe = fcntl(output.writeFD, F_GETNOSIGPIPE, 0)
      #endif
      try await MCPStdioSession.run(inputFD: file, outputFD: output.writeFD) { $0 }
      #if canImport(Darwin)
        #expect(fcntl(output.writeFD, F_GETNOSIGPIPE, 0) == noSigPipe)
      #endif
      #expect(RegressionFS.isDescriptorOpen(file))
      #expect(try nonblockingFlag(output.writeFD) == outputFlags)
      _ = close(output.writeFD)
      let received = try await RegressionFS.readPipeToEOF(from: output.readFD)
      #expect(received == "[1234]\n[last]\n[]\n")
    }

    @Test("Framing failure restores both pipe descriptors")
    func failedDecoder() async throws {
      let input = try RegressionFS.makePipe()
      defer { _ = close(input.readFD) }
      let output = try RegressionFS.makePipe()
      defer {
        _ = close(output.readFD)
        _ = close(output.writeFD)
      }
      let inputFlags = try nonblockingFlag(input.readFD)
      let outputFlags = try nonblockingFlag(output.writeFD)
      try RegressionFS.writeAll([0xFF, 10], to: input.writeFD)
      _ = close(input.writeFD)
      await #expect(throws: InspectorFramingError.invalidUTF8) {
        try await MCPStdioSession.run(inputFD: input.readFD, outputFD: output.writeFD) { $0 }
      }
      #expect(try nonblockingFlag(input.readFD) == inputFlags)
      #expect(try nonblockingFlag(output.writeFD) == outputFlags)
    }

    @Test("A backpressured final reply is fully flushed before EOF shuts down output")
    func delayedReader() async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-flush-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let path = "\(root)/lines"
      try POSIXFileIO.writeUTF8("request", to: path)
      let input = try RegressionFS.openPath(path, flags: O_RDONLY)
      defer { _ = close(input) }
      let output = try RegressionFS.makePipe()
      let reply = String(repeating: "x", count: 1_048_576)
      // Only the session owns the writer. Its completion signals EOF even on a short flush.
      async let session: Void = {
        defer { _ = close(output.writeFD) }
        try await MCPStdioSession.run(inputFD: input, outputFD: output.writeFD) { _ in reply }
      }()
      defer { _ = close(output.readFD) }
      let received = try await RegressionFS.readPipeToEOF(from: output.readFD)
      try await session
      try #require(received.utf8.count == reply.utf8.count + 1)
      #expect(received.hasSuffix("\n"))
      #expect(received.dropLast() == reply)
    }

    @Test("A reader closing its pipe is normal termination for redirected input")
    func brokenOutput() async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-broken-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let path = "\(root)/lines"
      try POSIXFileIO.writeUTF8("request", to: path)
      let input = try RegressionFS.openPath(path, flags: O_RDONLY)
      defer { _ = close(input) }
      let output = try RegressionFS.makePipe()
      defer { _ = close(output.writeFD) }
      _ = close(output.readFD)
      let flags = try nonblockingFlag(output.writeFD)
      try await MCPStdioSession.run(inputFD: input, outputFD: output.writeFD) { $0 }
      #expect(try nonblockingFlag(output.writeFD) == flags)
    }
  #endif

  #if !os(WASI)
    @Test("Cancel while peer holds input open or refuses to read output", arguments: [false, true])
    func cancelStalledPeer(stalledWrite: Bool) async throws {
      let reply = stalledWrite ? String(repeating: "x", count: 1_048_576) : "ack"
      let handleLine: @Sendable (String) async -> String? = { line in
        #expect(line == "request")
        return reply
      }
      var peerTransferred = false
      #if os(Windows)
        let input = try WindowsPipe()
        defer {
          input.closeRead()
          if !peerTransferred { input.closeWrite() }
        }
        try input.sendRequest()
        let output = try WindowsPipe()
        defer { output.closeWrite() }
        peerTransferred = true
        try await Self.checkCancellation {
          try output.hasData()
        } releasePeer: {
          input.closeWrite()
          output.closeRead()
        } run: {
          try await MCPStdioSession.runWindows(
            inputBits: input.readBits, outputBits: output.writeBits, handleLine: handleLine
          )
        }
      #else
        let root = try RegressionFS.makeTempDir(prefix: "serena-stalled-mcp")
        defer { try? PackageFileSystem.removeItemIfExists(at: root) }
        let path = "\(root)/lines"
        try POSIXFileIO.writeUTF8(stalledWrite ? "request\n" : "", to: path)
        let file = try RegressionFS.openPath(path, flags: O_RDWR)
        defer { _ = close(file) }
        let pipe = try RegressionFS.makePipe()
        let pipeFD = stalledWrite ? pipe.writeFD : pipe.readFD
        let peerFD = stalledWrite ? pipe.readFD : pipe.writeFD
        defer {
          _ = close(pipeFD)
          if !peerTransferred { _ = close(peerFD) }
        }
        let flags = try nonblockingFlag(pipeFD)
        if !stalledWrite { try RegressionFS.writeAll(Array("request\n".utf8), to: pipe.writeFD) }
        peerTransferred = true
        try await Self.checkCancellation {
          // Observe a real pending write, or the acknowledgement in the shared file description.
          if stalledWrite { return try Self.hasData(pipe.readFD) }
          let offset = lseek(file, 0, SEEK_CUR)
          try #require(offset >= 0)
          return offset > 0
        } releasePeer: {
          _ = close(peerFD)
        } run: {
          try await MCPStdioSession.run(
            inputFD: stalledWrite ? file : pipe.readFD,
            outputFD: stalledWrite ? pipe.writeFD : file,
            handleLine: handleLine
          )
        }
        #expect(RegressionFS.isDescriptorOpen(file))
        #expect(try nonblockingFlag(pipeFD) == flags)
      #endif
    }
  #endif

  #if !os(Windows) && !os(WASI)
    @safe
    private static func hasData(_ fd: Int32) throws -> Bool {
      var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let result = unsafe poll(&descriptor, 1, 0)
      if result < 0 && errno == EINTR { return false }
      try #require(result >= 0)
      return descriptor.revents & Int16(POLLIN) != 0
    }
  #endif

  static func checkCancellation(
    ready: () throws -> Bool,
    releasePeer: () -> Void,
    run: @escaping @Sendable () async throws -> Void
  ) async throws {
    let finished = Mutex(false)
    let done = AsyncStream<Void>.makeStream()
    try await withThrowingTaskGroup(of: Void.self) { group in
      // On watchdog cancellation, release the peer before the structured join can block.
      defer { releasePeer() }
      group.addTask {
        defer {
          finished.withLock { $0 = true }
          done.continuation.finish()
        }
        do {
          try await run()
        } catch is CancellationError where Task.isCancelled {}
      }
      while !finished.withLock({ $0 }), try !ready() {
        try await Task.sleep(for: .milliseconds(1))
      }
      #expect(!finished.withLock { $0 })
      group.cancelAll()
      for await _ in done.stream {}
      try Task.checkCancellation()
      try await group.waitForAll()
    }
  }
}

#if os(Windows)
  @safe
  private struct WindowsPipe: Sendable {
    let readBits: UInt
    let writeBits: UInt

    init() throws {
      var input: HANDLE?
      var output: HANDLE?
      let ok = unsafe CreatePipe(&input, &output, nil, 4_096)
      try #require(ok)
      readBits = UInt(bitPattern: input)
      writeBits = UInt(bitPattern: output)
    }

    func sendRequest() throws {
      var count: DWORD = 0
      let ok = Array("request\n".utf8).withUnsafeBytes { raw in
        unsafe WriteFile(
          HANDLE(bitPattern: writeBits), raw.baseAddress, DWORD(raw.count), &count, nil)
      }
      try #require(ok && count == 8)
    }

    func hasData() throws -> Bool {
      var available: DWORD = 0
      let ok = unsafe PeekNamedPipe(HANDLE(bitPattern: readBits), nil, 0, nil, &available, nil)
      try #require(ok)
      return available > 0
    }

    func closeRead() { _ = unsafe CloseHandle(HANDLE(bitPattern: readBits)) }
    func closeWrite() { _ = unsafe CloseHandle(HANDLE(bitPattern: writeBits)) }
  }
#endif
