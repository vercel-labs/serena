import SerenaCore
import Testing

@testable import SerenaCLIKit

#if !os(Windows) && !os(WASI)
  import SystemPackage
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #elseif canImport(Android)
    import Android
  #endif
#endif

@Suite("Dev stream output and bounded log batches")
struct DevLogBatchTests {
  private let root = PackageFileSystem.joinPath(
    POSIXFileIO.temporaryDirectory, "serena-dev-log-\(UInt64.random(in: .min ... .max))"
  )
  private var path: String { DevRunner.devLogFilePath(forPackagePath: root) }

  @Test("Small chunks share a batch and large chunks flush at exact byte boundaries")
  func capacityAndFinalFlush() async throws {
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let log = DevLogBatch(packagePath: root)
    let prefix: [UInt8] = [0xE2, 0x82]
    let payload = [UInt8](repeating: 0xAC, count: 2 * DevLogBatch.capacity + 17)
    log.append(RawSpan(elements: prefix.span))
    #expect(!POSIXFileIO.fileExists(at: path))
    log.append(RawSpan(elements: payload.span))
    #expect(PackageFileSystem.fileSize(at: path) == 2 * DevLogBatch.capacity)
    await log.withPeriodicFlush {}
    #expect(try POSIXFileIO.readBytes(at: path) == prefix + payload)
  }

  @Test(
    "Sparse output reaches disk while the child is running; cancellation drains the rest",
    .timeLimit(.minutes(1)))
  func periodicAndCancellationFlush() async throws {
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let log = DevLogBatch(packagePath: root)
    let first = Array("first\n".utf8)
    try await withThrowingDiscardingTaskGroup { group in
      group.addTask {
        await log.withPeriodicFlush {
          log.append(RawSpan(elements: first.span))
          // Park until cancellation so the final drain cannot satisfy the first read.
          let gate = AsyncStream<Void>.makeStream()
          defer { gate.continuation.finish() }
          for await _ in gate.stream {}
          log.append(RawSpan(elements: Array("last\n".utf8).span))
        }
      }
      while PackageFileSystem.fileSize(at: path) < first.count {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(DevRunner.readDevLogTail(at: path).lines == ["first"])
      group.cancelAll()
    }
    #expect(try POSIXFileIO.readUTF8(at: path) == "first\nlast\n")
  }

  @Test("Both child streams preserve their own byte order across shared batches")
  func concurrentStreams() async throws {
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let log = DevLogBatch(packagePath: root)
    let padding = String(repeating: "x", count: 128)
    await log.withPeriodicFlush {
      await withDiscardingTaskGroup { group in
        for stream in ["out", "err"] {
          group.addTask {
            for index in 0..<500 {
              let chunk = Array("\(stream):\(index):\(padding)\n".utf8)
              log.append(RawSpan(elements: chunk.span))
            }
          }
        }
      }
    }
    let lines = DevRunner.readDevLogTail(at: path, maxLines: 1_000).lines
    #expect(lines.count == 1_000)
    for stream in ["out", "err"] {
      let expected = (0..<500).map { "\(stream):\($0):\(padding)" }
      #expect(lines.filter { $0.hasPrefix(stream) } == expected)
    }
  }

  @Test("Ordinary appends retain file identity on POSIX; rotation keeps complete trailing lines")
  func rotation() throws {
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let limit = DevRunner.maxDevLogBytes
    let initial = [UInt8](repeating: 0x61, count: limit - 5)
    DevRunner.appendDevLogBytes(initial, inPackagePath: root)
    #if !os(Windows) && !os(WASI)
      let original = try FileDescriptor.open(FilePath(path), .readOnly)
      defer { try? original.close() }
    #endif
    DevRunner.appendDevLogBytes(Array("\nend\n".utf8), inPackagePath: root)
    #expect(PackageFileSystem.fileSize(at: path) == limit)
    #if !os(Windows) && !os(WASI)
      #expect(try original.seek(offset: 0, from: .end) == Int64(limit))
    #endif
    DevRunner.appendDevLogBytes(Array("next\n".utf8), inPackagePath: root)
    #expect(try POSIXFileIO.readUTF8(at: path) == "end\nnext\n")
    let oversized = [UInt8](repeating: 0x62, count: 2 * limit)
    DevRunner.appendDevLogBytes(oversized, inPackagePath: root)
    #expect(PackageFileSystem.fileSize(at: path) == limit / 2)
    try POSIXFileIO.writeBytes(oversized, to: path)
    DevRunner.appendDevLogBytes(Array("\nlast\n".utf8), inPackagePath: root)
    #expect(try POSIXFileIO.readUTF8(at: path) == "last\n")
  }

  #if !os(Windows) && !os(WASI)
    @Test("Log writes reject symlinks and FIFOs without replacing them or changing the target")
    func specialFiles() throws {
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      try PackageFileSystem.createDirectory(
        at: DevRunner.serenaStateDirectory(forPackagePath: root))
      let target = PackageFileSystem.joinPath(root, "target")
      try POSIXFileIO.writeUTF8("untouched", to: target)
      try PackageFileSystem.createSymbolicLink(at: path, destination: target)
      DevRunner.appendDevLogBytes([1], inPackagePath: root)
      #expect(try POSIXFileIO.readUTF8(at: target) == "untouched")
      #expect(!DevRunner.readDevLogTail(at: path).exists)
      try PackageFileSystem.removeItemIfExists(at: path)
      let linked = target.withCString { source in
        path.withCString { destination in unsafe link(source, destination) == 0 }
      }
      try #require(linked)
      DevRunner.appendDevLogBytes([1], inPackagePath: root)
      #expect(try POSIXFileIO.readUTF8(at: target) == "untouched")
      try PackageFileSystem.removeItemIfExists(at: path)
      let madeFIFO = path.withCString { ptr in unsafe mkfifo(ptr, 0o600) == 0 }
      try #require(madeFIFO)
      DevRunner.appendDevLogBytes([2], inPackagePath: root)
      #expect(PackageFileSystem.fileExists(at: path))
      #expect(!DevRunner.readDevLogTail(at: path).exists)
    }

    @Test("Stream passthrough writes the whole buffer")
    func passthrough() throws {
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      try PackageFileSystem.createDirectory(at: root)
      let output = PackageFileSystem.joinPath(root, "stdout")
      let fd = try FileDescriptor.open(
        FilePath(output), .writeOnly, options: [.create, .exclusiveCreate],
        permissions: .ownerReadWrite
      )
      defer { try? fd.close() }
      let bytes = [UInt8](repeating: 0xFE, count: 123_456)
      DevStreamIO.writeSpan(RawSpan(elements: bytes.span), to: fd)
      #expect(try POSIXFileIO.readBytes(at: output) == bytes)
    }
  #endif

  #if !os(Windows) && !os(WASI)
    @Test("A closed output pipe neither kills the process nor leaves SIGPIPE masked")
    func brokenPipe() async {
      await #expect(processExitsWith: .success) {
        _ = alarm(10)
        let pipe = try FileDescriptor.pipe(options: [.closeOnExec])
        defer { try? pipe.writeEnd.close() }
        try pipe.readEnd.close()
        // Exercise the default disposition in this isolated test process, not the test runner.
        _ = signal(SIGPIPE, SIG_DFL)
        var set = sigset_t()
        unsafe sigemptyset(&set)
        unsafe sigaddset(&set, SIGPIPE)
        guard unsafe pthread_sigmask(SIG_UNBLOCK, &set, nil) == 0 else { exit(1) }
        let bytes: [UInt8] = [1]
        DevStreamIO.writeSpan(RawSpan(elements: bytes.span), to: pipe.writeEnd)
        #if canImport(Darwin)
          guard fcntl(pipe.writeEnd.rawValue, F_GETNOSIGPIPE) == 0 else { exit(3) }
        #endif
        guard unsafe pthread_sigmask(SIG_BLOCK, nil, &set) == 0,
          unsafe sigismember(&set, SIGPIPE) == 0
        else { exit(2) }
      }
    }
  #endif
}
