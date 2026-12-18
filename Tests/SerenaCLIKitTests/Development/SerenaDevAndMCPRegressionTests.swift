import NIOCore
import SerenaAppTooling
import SerenaCore
import SerenaInspector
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
#endif

private final class GenerationInspectorTarget: InspectorTarget {
  let generation: Int64

  init(generation: Int64) {
    self.generation = generation
  }

  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    switch method {
    case "perf.metrics", "tree.dump":
      return .object(["generation": .int(generation), "method": .string(method)])
    case "slow.ping":
      try await Task.sleep(for: .milliseconds(120))
      return .object(["generation": .int(generation), "slow": .bool(true)])
    default:
      throw JSONRPCError.makeMethodNotFound(method)
    }
  }
}

private struct EchoTransport: MCPInspectorTransport {
  func call(method: String, params: JSONValue?) async throws -> JSONValue {
    .object(["method": .string(method)])
  }
}

@safe
enum RegressionFS {
  static func makeTempDir(prefix: String) throws -> String {
    let path = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "\(prefix)-\(CoreAtomicFileIO.currentProcessID())-\(UInt32.random(in: 100_000...999_999))"
    )
    try PackageFileSystem.createDirectory(at: path)
    return path
  }

  static func uniqueSocketPath(prefix: String) -> String {
    let nonce = UInt32.random(in: 100_000...999_999)
    return PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "\(prefix)-\(CoreAtomicFileIO.currentProcessID())-\(nonce).sock"
    )
  }

  static func createStaleUnixSocket(at path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let address = try SocketAddress(unixDomainSocketPath: path)
      #if os(Linux) && !canImport(Musl)
        let streamType = Int32(SOCK_STREAM.rawValue)
      #else
        let streamType = SOCK_STREAM
      #endif
      let fd = socket(AF_UNIX, streamType, 0)
      guard fd >= 0 else {
        throw FileIOError.openFailed(path: path, errno: errno)
      }
      defer { _ = close(fd) }
      let status = unsafe address.withSockAddr { ptr, size in
        unsafe bind(fd, ptr, socklen_t(size))
      }
      guard status == 0 else {
        throw FileIOError.openFailed(path: path, errno: errno)
      }
    #endif
  }

  #if !os(Windows) && !os(WASI)
    static func openPath(_ path: String, flags: Int32, mode: mode_t = 0) throws -> Int32 {
      let fd = path.withCString { pointer in
        unsafe open(pointer, flags, mode)
      }
      guard fd >= 0 else {
        throw FileIOError.openFailed(path: path, errno: errno)
      }
      return fd
    }

    static func makePipe() throws -> (readFD: Int32, writeFD: Int32) {
      var fds: [Int32] = [-1, -1]
      let rc = fds.withUnsafeMutableBufferPointer { buf in
        guard let base = buf.baseAddress else { return Int32(-1) }
        return unsafe pipe(base)
      }
      guard rc == 0 else {
        throw FileIOError.openFailed(path: "pipe", errno: errno)
      }
      return (fds[0], fds[1])
    }

    static func writeAll(_ bytes: [UInt8], to fd: Int32) throws {
      var offset = 0
      while offset < bytes.count {
        let written: Int = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe write(fd, base.advanced(by: offset), bytes.count - offset)
        }
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          throw FileIOError.writeFailed(path: "pipe", errno: errno)
        }
      }
    }

    static func isDescriptorOpen(_ fd: Int32) -> Bool {
      fcntl(fd, F_GETFL, 0) != -1
    }

    static func readPipeToEOF(from fd: Int32) async throws -> String {
      try #require(fcntl(fd, F_SETFL, O_NONBLOCK) == 0)
      var bytes: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: 16_384)
      while true {
        try Task.checkCancellation()
        let count = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(fd, base, raw.count)
        }
        if count > 0 {
          bytes.append(contentsOf: scratch.prefix(count))
        } else if count == 0 {
          return try #require(String(validating: bytes, as: UTF8.self))
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          try await Task.sleep(for: .milliseconds(1))
        } else if errno != EINTR {
          throw FileIOError.readFailed(path: "pipe", errno: errno)
        }
      }
    }
  #endif
}

@Suite("Scaffolder, DevRunner & MCP Bridge Regressions")
struct SerenaDevAndMCPRegressionTests {
  @Test("Scaffolder escapes paths/identities, emits @main ToolingApp, and rejects reserved names")
  func scaffolderEscapingReservedNamesAndExistingFile() throws {
    let input = "a\\b\"c\nd\re\tf\0g\u{2028}h\u{2029}\u{07}"
    let escaped = ProjectScaffolder.escapeSwiftStringLiteral(input)
    #expect(escaped == "a\\\\b\\\"c\\nd\\re\\tf\\0g\\u{2028}h\\u{2029}\\u{7}")
    #expect(ProjectScaffolder.sanitizePackageIdentity("bad\"\\name\n") == "badname")
    #expect(ProjectScaffolder.sanitizePackageIdentity("\"\\") == "serena")

    let root = try RegressionFS.makeTempDir(prefix: "serena-reg-init")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let quotedPath = "/tmp/my \"quoted\"\\serena\"dir"
    let appDir = "\(root)/CleanApp"
    let options = InitOptions(name: "CleanApp", outputDirectory: appDir, serenaPath: quotedPath)
    try ProjectScaffolder.scaffold(options)
    let manifest = try POSIXFileIO.readUTF8(at: "\(appDir)/Package.swift")
    #expect(manifest.contains(".package(path: \"/tmp/my \\\"quoted\\\"\\\\serena\\\"dir\")"))
    #expect(manifest.contains(".product(name: \"Serena\", package: \"serenadir\")"))
    #expect(manifest.contains(".product(name: \"SerenaAppTooling\", package: \"serenadir\")"))
    #expect(manifest.contains(".product(name: \"SerenaTesting\", package: \"serenadir\")"))

    #expect(!POSIXFileIO.fileExists(at: "\(appDir)/Sources/CleanApp/main.swift"))
    let counterApp = try POSIXFileIO.readUTF8(at: "\(appDir)/Sources/CleanApp/CleanAppApp.swift")
    #expect(counterApp.contains("import SerenaAppTooling"))
    #expect(counterApp.contains("@main"))
    #expect(counterApp.contains("struct CleanAppApp: ToolingApp"))
    #expect(counterApp.contains("Window(\"CleanApp\""))

    let wsDir = "\(root)/CleanWorkspace"
    try ProjectScaffolder.scaffold(
      InitOptions(name: "CleanWorkspace", outputDirectory: wsDir, template: .workspace)
    )
    #expect(!POSIXFileIO.fileExists(at: "\(wsDir)/Sources/CleanWorkspace/main.swift"))
    let wsApp = try POSIXFileIO.readUTF8(
      at: "\(wsDir)/Sources/CleanWorkspace/CleanWorkspaceApp.swift"
    )
    #expect(wsApp.contains("import SerenaAppTooling"))
    #expect(wsApp.contains("@main"))
    #expect(wsApp.contains("struct CleanWorkspaceApp: ToolingApp"))
    #expect(wsApp.contains("Window(\"CleanWorkspace\""))

    // Reject existing regular file without --force; allow replacement with --force.
    let existingFile = "\(root)/ExistingFile"
    try POSIXFileIO.writeUTF8("hello", to: existingFile)
    #expect(throws: PackageError.self) {
      try ProjectScaffolder.scaffold(
        InitOptions(name: "FromFile", outputDirectory: existingFile, overwrite: false)
      )
    }
    try ProjectScaffolder.scaffold(
      InitOptions(name: "FromFile", outputDirectory: existingFile, overwrite: true)
    )
    #expect(PackageFileSystem.isDirectory(at: existingFile))

    let rejectedNames = [
      "class", "struct", "enum", "func", "import", "default", "self", "Self", "package", "actor",
      "Serena", "serena", "Swift", "Observation",
      "CON", "con", "PRN", "AUX", "NUL", "COM1", "com9", "LPT1", "lpt9",
    ]
    for name in rejectedNames {
      #expect(throws: PackageError.self) { try InitOptions.validatePackageName(name) }
    }
  }

  #if !canImport(Subprocess)
    @Test("DevRunner allows dry runs and rejects launching before creating session state")
    func devRunnerWithoutSubprocess() async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-reg-dev")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      var options = DevOptions(product: "Demo", packagePath: root, once: true, dryRun: true)
      #expect(try await DevRunner.run(options) == 0)
      options.dryRun = false
      let error = PackageError.commandFailed(
        command: "serena dev", status: "unsupported",
        stderr: "Subprocess is unavailable on this platform")
      await #expect(throws: error) { try await DevRunner.run(options) }
      #expect(!PackageFileSystem.fileExists(at: "\(root)/.serena"))
    }
  #endif

  @Test("DevRunner keeps auto-detected tokens.json package-relative without double prefixing")
  func devRunnerRelativeTokensNoDoublePrefix() throws {
    let root = try RegressionFS.makeTempDir(prefix: "serena-reg-dev")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let pkgDir = "\(root)/DemoApp"
    try ProjectScaffolder.scaffold(InitOptions(name: "DemoApp", outputDirectory: pkgDir))

    let options = DevOptions(
      product: "DemoApp", packagePath: pkgDir, inspectorSocketPath: "\(root)/dev.sock")
    let resolved = DevRunner.resolveTokensPath(for: options)
    #expect(resolved == "tokens.json")

    let plan = try DevRunner.plan(options)
    #expect(plan.contains { $0.contains("--hot-tokens tokens.json") })
    #expect(plan.allSatisfy { !$0.contains("DemoApp/DemoApp") })

    let roots = DevRunner.effectiveWatchRoots(options: options, resolvedTokensPath: resolved)
    let before = SourceTreeSnapshot.capture(roots: roots, baseDirectory: pkgDir)
    #expect(before.entries["\(pkgDir)/tokens.json"] != nil)

    try POSIXFileIO.writeUTF8("{\"colorScheme\":\"light\"}\n", to: "\(pkgDir)/tokens.json")
    let after = SourceTreeSnapshot.capture(roots: roots, baseDirectory: pkgDir)
    let delta = SourceTreeSnapshot.diff(from: before, to: after)
    #expect(delta.tokenFileChanged)
    #expect(delta.swiftFilesChanged.isEmpty)
  }

  @Test("removeSocketIfPresent removes only real UDS files and preserves files, dirs, and symlinks")
  func removeSocketIfPresentPreservesNonSockets() throws {
    let root = try RegressionFS.makeTempDir(prefix: "serena-reg-sock")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let regularFile = "\(root)/regular.txt"
    let nestedDir = "\(root)/subdir"

    try POSIXFileIO.writeUTF8("keep", to: regularFile)
    try PackageFileSystem.createDirectory(at: nestedDir)

    PackageFileSystem.removeSocketIfPresent(at: regularFile)
    PackageFileSystem.removeSocketIfPresent(at: nestedDir)

    #expect(PackageFileSystem.isRegularFile(at: regularFile))
    #expect(PackageFileSystem.isDirectory(at: nestedDir))

    #if !os(Windows)
      let symlinkPath = "\(root)/link-to-regular"
      let socketPath = RegressionFS.uniqueSocketPath(prefix: "serena-reg-uds")
      defer { POSIXFileIO.removeIfExists(at: socketPath) }

      try PackageFileSystem.createSymbolicLink(at: symlinkPath, destination: regularFile)
      try RegressionFS.createStaleUnixSocket(at: socketPath)

      PackageFileSystem.removeSocketIfPresent(at: symlinkPath)
      PackageFileSystem.removeSocketIfPresent(at: socketPath)

      #expect(PackageFileSystem.fileExists(at: symlinkPath))
      #expect(!PackageFileSystem.fileExists(at: socketPath))
    #endif
  }

  @Test("MCPStdioLineBuffer handles pipelining, per-line caps, CRLF, EOF tail, and bad UTF-8")
  func mcpLineBufferFramingEdgeCases() throws {
    // Two valid 12-byte lines arriving in one 26-byte chunk (> maxLineBytes=16 combined).
    var framer = MCPStdioLineBuffer(maxLineBytes: 16)
    let pipelined = Array("{\"id\":1,\"a\":1}\n{\"id\":2,\"a\":2}\n".utf8)
    let batch = try framer.append(pipelined)
    #expect(batch == ["{\"id\":1,\"a\":1}", "{\"id\":2,\"a\":2}"])
    #expect(try framer.finish() == nil)

    // Split CRLF at exact maxLineBytes boundary + unterminated tail at EOF.
    var splitFramer = MCPStdioLineBuffer(maxLineBytes: 8)
    #expect(try splitFramer.append(Array("12345678\r".utf8)).isEmpty)
    #expect(try splitFramer.append(Array("\nfinal".utf8)) == ["12345678"])
    #expect(try splitFramer.finish() == "final")

    // Single line exceeding maxLineBytes throws immediately without waiting for newline.
    var capped = MCPStdioLineBuffer(maxLineBytes: 8)
    #expect(throws: PackageError.self) {
      _ = try capped.append(Array("123456789".utf8))
    }

    // Invalid UTF-8 rejected strictly.
    var utf8Check = MCPStdioLineBuffer(maxLineBytes: 64)
    #expect(throws: PackageError.self) { _ = try utf8Check.append([0xFF, 0xFE, 0x0A]) }
  }

  @Test("MCPServerBridge preserves string/null IDs and responds to ID-bearing notifications")
  func mcpStringNullIDsAndIDBearingNotification() async throws {
    let transport = EchoTransport()

    let strIDRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":\"req-42\",\"method\":\"ping\"}",
      client: transport
    )
    let strResp = try JSONRPCResponse.parse(#require(strIDRaw))
    #expect(strResp.id == .string("req-42"))
    #expect(strResp.result == .object([:]))

    let nullIDRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}",
      client: transport
    )
    let nullResp = try JSONRPCResponse.parse(#require(nullIDRaw))
    #expect(nullResp.id == .null)
    #expect(nullResp.result == .object([:]))

    let idNotifRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"notifications/initialized\"}",
      client: transport
    )
    let idNotifResp = try JSONRPCResponse.parse(#require(idNotifRaw))
    #expect(idNotifResp.id == .int(99))
    #expect(idNotifResp.error?.code == JSONRPCError.methodNotFound)
  }
}

extension SerenaDevAndMCPRegressionTests {
  @Test(
    "ReconnectingMCPInspectorTransport survives cancellation, reconnects on restart, and closes")
  func reconnectingTransportCancellationAndRestart() async throws {
    let socketPath = RegressionFS.uniqueSocketPath(prefix: "serena-reg-reconnect")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server1 = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: GenerationInspectorTarget(generation: 1)
    )
    let task1 = Task { try await server1.run() }
    _ = try await server1.waitUntilListening()

    let transport = ReconnectingMCPInspectorTransport(socketPath: socketPath)
    let first = try await transport.call(method: "perf.metrics", params: nil)
    #expect(first["generation"]?.intValue == 1)

    // Mid-flight cancelled caller throws CancellationError without closing the healthy connection.
    let inFlightTask = Task {
      try await transport.call(method: "slow.ping", params: nil)
    }
    try await Task.sleep(for: .milliseconds(25))
    inFlightTask.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await inFlightTask.value
    }
    let afterCancel = try await transport.call(method: "perf.metrics", params: nil)
    #expect(afterCancel["generation"]?.intValue == 1)

    // Stop server 1 and start server 2 on the same UDS socket path.
    task1.cancel()
    _ = try? await task1.value

    let server2 = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: GenerationInspectorTarget(generation: 2)
    )
    let task2 = Task { try await server2.run() }
    do {
      _ = try await server2.waitUntilListening()
      let reconnected = try await transport.call(method: "perf.metrics", params: nil)
      #expect(reconnected["generation"]?.intValue == 2)

      await transport.close()
      await #expect(throws: InspectorClientError.connectionClosed) {
        _ = try await transport.call(method: "perf.metrics", params: nil)
      }

      task2.cancel()
      _ = try? await task2.value
    } catch {
      await transport.close()
      task2.cancel()
      _ = try? await task2.value
      throw error
    }
  }

  @Test("SourceTreeSnapshot.captureAsync scans .swift and .json edits off the cooperative pool")
  func asyncSourceTreeSnapshotCapture() async throws {
    let root = try RegressionFS.makeTempDir(prefix: "serena-reg-async-snap")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    let srcDir = PackageFileSystem.joinPath(root, "Sources")
    try PackageFileSystem.createDirectory(at: srcDir)
    let swiftFile = PackageFileSystem.joinPath(srcDir, "App.swift")
    let tokenFile = PackageFileSystem.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8("let x = 1\n", to: swiftFile)
    try POSIXFileIO.writeUTF8("{\"accent\":\"#2563eb\"}\n", to: tokenFile)

    let before = await SourceTreeSnapshot.captureAsync(
      roots: ["Sources", "tokens.json"],
      baseDirectory: root
    )
    #expect(before.entries[swiftFile] != nil)
    #expect(before.entries[tokenFile] != nil)

    try POSIXFileIO.writeUTF8("let x = 222\n", to: swiftFile)
    let after = await SourceTreeSnapshot.captureAsync(
      roots: ["Sources", "tokens.json"],
      baseDirectory: root
    )
    let delta = SourceTreeSnapshot.diff(from: before, to: after)
    #expect(delta.requiresRebuild)
    #expect(delta.swiftFilesChanged == [swiftFile])
    #expect(!delta.tokenFileChanged)
  }

  #if !os(Windows) && !os(WASI)
    @Test(
      "MCPStdioSession serves NIOPipeBootstrap round-trip, half-closure EOF, and cancellation",
      .timeLimit(.minutes(1)))
    func mcpStdioNIOPipeRoundTripAndCancellation() async throws {
      let (inRead, inWrite) = try RegressionFS.makePipe()
      defer { _ = close(inRead) }
      do {
        defer { _ = close(inWrite) }
        let requestLine = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n"
        try RegressionFS.writeAll(Array(requestLine.utf8), to: inWrite)
      }
      let (outRead, outWrite) = try RegressionFS.makePipe()
      defer { _ = close(outRead) }
      let transport = EchoTransport()
      do {
        defer { _ = close(outWrite) }
        try await MCPStdioSession.run(inputFD: inRead, outputFD: outWrite) { line in
          await MCPServerBridge.handleLine(line, client: transport)
        }
        #expect(RegressionFS.isDescriptorOpen(inRead))
        #expect(RegressionFS.isDescriptorOpen(outWrite))
      }
      let replyText = try await RegressionFS.readPipeToEOF(from: outRead)
      try #require(replyText.hasSuffix("\n"))
      let parsed = try JSONRPCResponse.parse(String(replyText.dropLast()))
      #expect(parsed.id == .int(7))
      #expect(parsed.result == .object([:]))

      let (idleOutRead, idleOutWrite) = try RegressionFS.makePipe()
      defer {
        _ = close(idleOutRead)
        _ = close(idleOutWrite)
      }
      let (idleInRead, idleInWrite) = try RegressionFS.makePipe()
      defer { _ = close(idleInRead) }
      try await MCPStdioTests.checkCancellation {
        // O_NONBLOCK proves NIO has begun bootstrap, not that registration is complete.
        let flags = fcntl(idleInRead, F_GETFL, 0)
        try #require(flags >= 0)
        return flags & O_NONBLOCK != 0
      } releasePeer: {
        _ = close(idleInWrite)
      } run: {
        try await MCPStdioSession.run(inputFD: idleInRead, outputFD: idleOutWrite) { line in
          await MCPServerBridge.handleLine(line, client: transport)
        }
      }
    }

    @Test("MCPStdioSession routes /dev/null and regular files through fallback without EPERM")
    func mcpStdioDevNullAndRegularFileFallback() async throws {
      let devNullIn = try RegressionFS.openPath("/dev/null", flags: O_RDONLY)
      let devNullOut = try RegressionFS.openPath("/dev/null", flags: O_WRONLY)
      defer {
        _ = close(devNullIn)
        _ = close(devNullOut)
      }

      #expect(!MCPStdioSession.isPipeCompatibleDescriptor(devNullIn))
      #expect(!MCPStdioSession.isPipeCompatibleDescriptor(devNullOut))

      let transport = EchoTransport()
      try await MCPStdioSession.run(inputFD: devNullIn, outputFD: devNullOut) { line in
        await MCPServerBridge.handleLine(line, client: transport)
      }
      #expect(RegressionFS.isDescriptorOpen(devNullIn))
      #expect(RegressionFS.isDescriptorOpen(devNullOut))

      let root = try RegressionFS.makeTempDir(prefix: "serena-reg-mcp-file")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let inFile = PackageFileSystem.joinPath(root, "in.jsonl")
      let outFile = PackageFileSystem.joinPath(root, "out.jsonl")
      try POSIXFileIO.writeUTF8("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\"}\n", to: inFile)

      let fileIn = try RegressionFS.openPath(inFile, flags: O_RDONLY)
      let fileOut = try RegressionFS.openPath(
        outFile,
        flags: O_WRONLY | O_CREAT | O_TRUNC,
        mode: mode_t(0o600)
      )
      defer {
        _ = close(fileIn)
        _ = close(fileOut)
      }
      #expect(!MCPStdioSession.isPipeCompatibleDescriptor(fileIn))
      try await MCPStdioSession.run(inputFD: fileIn, outputFD: fileOut) { line in
        await MCPServerBridge.handleLine(line, client: transport)
      }
      let outLine = try POSIXFileIO.readUTF8(at: outFile).trimmingASCIIWhitespace()
      let parsed = try JSONRPCResponse.parse(outLine)
      #expect(parsed.id == .int(11))
      #expect(parsed.result == .object([:]))
    }
  #endif

  @Test("POSIXFileIO.extractInt64 handles FoundationEssentials UInt and clamps UInt.max safely")
  func posixFileIOExtractInt64HandlesUIntAndClamping() {
    #expect(POSIXFileIO.extractInt64(UInt(4_096)) == 4_096)
    #expect(POSIXFileIO.extractInt64(UInt.max) == Int64.max)
    #expect(POSIXFileIO.extractInt64(UInt64.max) == Int64.max)
    #expect(POSIXFileIO.extractInt64(Int64(-42)) == -42)
    #expect(POSIXFileIO.extractInt64(UInt32(99)) == 99)
    #expect(POSIXFileIO.extractInt64(Int32(-7)) == -7)
    #expect(POSIXFileIO.extractInt64(nil) == nil)
    #expect(POSIXFileIO.extractInt64("4096") == nil)
  }
}
