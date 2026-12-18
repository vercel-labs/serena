#if os(macOS) || os(Linux)
  import Synchronization
  import Testing

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  internal struct MockDylibConfig: Sendable {
    var includeQueuedRaise: Bool = true
    var multiTreeABI: Bool = true
    var includeActionRequestFree: Bool = true
    var includeNodeSetSelected: Bool = true
    var includeWordStarts: Bool = true
    var invokeInitTwice: Bool = false
    var delayedActivation: Bool = false
    var fireRetiredActionOnReopen: Bool = false
    var fireActionOnFree: Bool = false
    var sleepOnFreeMs: Int = 0
    var emitSampleActionsOnUpdate: Bool = true
  }

  @safe
  internal enum MockDylibHarness {
    private static let counter = Atomic<UInt64>(0)

    static var sharedLibraryExtension: String {
      #if os(macOS)
        return "dylib"
      #else
        return "so"
      #endif
    }

    static func buildMockDylib(
      tag: String,
      includeQueuedRaise: Bool
    ) throws -> (dylibPath: String, logPath: String, sourcePath: String) {
      try buildMockDylib(
        tag: tag,
        config: MockDylibConfig(includeQueuedRaise: includeQueuedRaise)
      )
    }

    static func buildMockDylib(
      tag: String,
      config: MockDylibConfig
    ) throws -> (dylibPath: String, logPath: String, sourcePath: String) {
      let id = counter.wrappingAdd(1, ordering: .relaxed).newValue
      let pid = getpid()
      let prefix = "/tmp/serena_ak_mock_\(tag)_\(pid)_\(id)"
      let sourcePath = "\(prefix).c"
      let dylibPath = "\(prefix).\(sharedLibraryExtension)"
      let logPath = "\(prefix).log"
      let source = MockDylibSourceBuilder.build(logPath: logPath, config: config)
      try writeFile(path: sourcePath, content: source)

      let exitCode = compileSharedLibrary(dylibPath: dylibPath, sourcePath: sourcePath)
      #expect(exitCode == 0, "Failed to compile mock AccessKit dylib")
      return (dylibPath, logPath, sourcePath)
    }

    private static func compileSharedLibrary(dylibPath: String, sourcePath: String) -> Int32 {
      #if os(macOS)
        // Use the SDK-aware system driver even when Swiftly is first in the parent PATH.
        let compilers = ["/usr/bin/clang", "cc"]
      #else
        let compilers = ["clang", "cc"]
      #endif
      var lastStatus: Int32 = -1
      for compiler in compilers {
        let status = runCompiler(
          executable: compiler,
          args: [compiler, "-shared", "-fPIC", "-O1", "-o", dylibPath, sourcePath]
        )
        if status == 0 {
          return 0
        }
        lastStatus = status
      }
      return lastStatus
    }

    static func cleanup(paths: [String]) {
      for path in paths {
        _ = path.withCString { unsafe unlink($0) }
      }
    }

    static func readTextFile(path: String) -> String {
      let fd = path.withCString { unsafe open($0, O_RDONLY) }
      guard fd >= 0 else { return "" }
      defer { _ = close(fd) }
      var bytes: [UInt8] = []
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = chunk.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(fd, base, raw.count)
        }
        if count <= 0 { break }
        bytes.append(contentsOf: chunk[0..<count])
      }
      return String(decoding: bytes, as: UTF8.self)
    }

    private static func writeFile(path: String, content: String) throws {
      let fd = path.withCString {
        unsafe open($0, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o644))
      }
      precondition(fd >= 0, "Failed to create mock C source at \(path)")
      defer { _ = close(fd) }
      let bytes = Array(content.utf8)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < raw.count {
          let step = unsafe write(fd, base.advanced(by: written), raw.count - written)
          if step <= 0 { break }
          written += step
        }
      }
    }

    private static func runCompiler(executable: String, args: [String]) -> Int32 {
      let envStrings = [
        "PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "TMPDIR=/tmp",
      ]
      var cArgs = unsafe makeCStringArray(args)
      defer { unsafe freeCStringArray(cArgs) }
      var cEnv = unsafe makeCStringArray(envStrings)
      defer { unsafe freeCStringArray(cEnv) }
      var pid: pid_t = 0
      let spawnStatus = executable.withCString { cExec in
        unsafe posix_spawnp(&pid, cExec, nil, nil, &cArgs, &cEnv)
      }
      guard spawnStatus == 0 else { return spawnStatus }
      var waitStatus: Int32 = 0
      _ = unsafe waitpid(pid, &waitStatus, 0)
      return (waitStatus & 0x7F) == 0 ? ((waitStatus >> 8) & 0xFF) : -1
    }

    @unsafe
    private static func makeCStringArray(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] {
      var result: [UnsafeMutablePointer<CChar>?] = unsafe []
      unsafe result.reserveCapacity(values.count + 1)
      for value in values {
        let dup: UnsafeMutablePointer<CChar>? = value.withCString { unsafe strdup($0) }
        unsafe result.append(dup)
      }
      unsafe result.append(nil)
      return unsafe result
    }

    @unsafe
    private static func freeCStringArray(_ pointers: [UnsafeMutablePointer<CChar>?]) {
      let count = unsafe pointers.count
      for idx in 0..<count {
        if let ptr = unsafe pointers[idx] {
          unsafe free(ptr)
        }
      }
    }
  }
#endif
