import SerenaCore
import Synchronization
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#endif

private final class ConditionSignalContext: Sendable {
  let lock = OSConditionLock()
  let ready = Mutex(false)
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
  @safe
  private func spawnDelayedSignalThread(_ context: ConditionSignalContext) -> Bool {
    let raw = unsafe Unmanaged.passRetained(context).toOpaque()
    #if canImport(Darwin)
      var tid: pthread_t?
      let status = unsafe pthread_create(
        &tid,
        nil,
        { ptr in
          let ctx = unsafe Unmanaged<ConditionSignalContext>.fromOpaque(ptr).takeRetainedValue()
          var req = timespec(tv_sec: 0, tv_nsec: 20_000_000)
          _ = unsafe nanosleep(&req, nil)
          ctx.lock.withLock {
            ctx.ready.withLock { $0 = true }
            ctx.lock.broadcast()
          }
          return nil
        },
        raw
      )
      guard status == 0, let joined = unsafe tid else {
        unsafe Unmanaged<ConditionSignalContext>.fromOpaque(raw).release()
        return false
      }
      _ = unsafe pthread_detach(joined)
      return true
    #else
      let body: @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? = { ptr in
        guard let ptr = unsafe ptr else { return nil }
        let ctx = unsafe Unmanaged<ConditionSignalContext>.fromOpaque(ptr).takeRetainedValue()
        var req = timespec(tv_sec: 0, tv_nsec: 20_000_000)
        _ = unsafe nanosleep(&req, nil)
        ctx.lock.withLock {
          ctx.ready.withLock { $0 = true }
          ctx.lock.broadcast()
        }
        return nil
      }
      #if canImport(Musl)
        var tid: pthread_t?
        let status = unsafe pthread_create(&tid, nil, body, raw)
        guard status == 0, let joined = unsafe tid else {
          unsafe Unmanaged<ConditionSignalContext>.fromOpaque(raw).release()
          return false
        }
        _ = unsafe pthread_detach(joined)
        return true
      #else
        var tid: pthread_t = 0
        let status = unsafe pthread_create(&tid, nil, body, raw)
        guard status == 0 else {
          unsafe Unmanaged<ConditionSignalContext>.fromOpaque(raw).release()
          return false
        }
        _ = pthread_detach(tid)
        return true
      #endif
    #endif
  }
#endif

@Suite("SerenaCore Primitives")
struct CorePrimitivesTests {
  @Test("NodeID supports RawRepresentable, integer literal, Hashable, Codable, and description")
  func nodeIDBasics() throws {
    let a: NodeID = 42
    let b = NodeID(42)
    let c = NodeID(rawValue: 42)
    let d = NodeID(99)
    #expect(a == b)
    #expect(b == c)
    #expect(a != d)
    #expect(a.rawValue == 42)
    #expect(a.description == "NodeID(42)")

    var set: Set<NodeID> = [a, b, d]
    #expect(set.count == 2)
    set.remove(a)
    #expect(set == [d])

    let encoded = try JSONEncoder().encode(a)
    let decoded = try JSONDecoder().decode(NodeID.self, from: encoded)
    #expect(decoded == a)
  }

  @Test("NativeSurfaceHandle and NativeSurfaceDescriptor preserve bit patterns and equality")
  func nativeSurfaceHandleAndDescriptor() {
    let nullHandle = NativeSurfaceHandle(bitPattern: 0)
    let validHandle = NativeSurfaceHandle(bitPattern: 0xDEAD_BEEF)
    let otherHandle = NativeSurfaceHandle(bitPattern: 0xCAFE_BABE)
    #expect(nullHandle.isNull)
    #expect(!validHandle.isNull)
    #expect(validHandle.bitPattern == 0xDEAD_BEEF)

    let descriptors: [NativeSurfaceDescriptor] = [
      .metalLayer(validHandle),
      .wayland(display: validHandle, surface: otherHandle),
      .xlib(display: validHandle, window: 1234),
      .xcb(connection: validHandle, window: 5678),
      .win32(hinstance: validHandle, hwnd: otherHandle),
      .androidNativeWindow(validHandle),
    ]
    #expect(Set(descriptors).count == 6)
    #expect(descriptors[0] == .metalLayer(NativeSurfaceHandle(bitPattern: 0xDEAD_BEEF)))
  }

  @Test("DynamicLibrary rejects invalid paths and opens standard system library symbols")
  func dynamicLibraryLookup() {
    #expect(DynamicLibrary(path: "") == nil)
    #expect(DynamicLibrary(path: "bad\0path") == nil)
    #expect(DynamicLibrary(path: "/nonexistent/serena_does_not_exist.dylib") == nil)

    #if os(macOS) || os(iOS)
      let candidates = ["/usr/lib/libSystem.B.dylib"]
      let expectedSymbol = "strlen"
    #elseif os(Linux)
      let candidates = ["libc.so.6", "libc.so", "libc.musl-x86_64.so.1", "libc.musl-aarch64.so.1"]
      let expectedSymbol = "strlen"
    #elseif os(Windows)
      let candidates = ["kernel32.dll"]
      let expectedSymbol = "GetCurrentProcessId"
    #else
      let candidates: [String] = []
      let expectedSymbol = ""
    #endif

    guard !candidates.isEmpty else { return }
    let lib = DynamicLibrary.openFirst(in: ["/nonexistent/foo.so"] + candidates)
    #expect(lib != nil)
    if let lib {
      #expect(lib.hasSymbol(named: expectedSymbol))
      #expect(lib.symbolAddress(named: expectedSymbol) != nil)
      #expect(lib.symbolAddress(named: "") == nil)
      #expect(lib.symbolAddress(named: "bad\0sym") == nil)
      #expect(lib.symbolAddress(named: "serena_nonexistent_symbol_xyz") == nil)
    }
  }

  @Test("LRUCache enforces entry and byte budgets, promotes on get, and invokes onEvict")
  func lruCacheBehavior() {
    var cache = LRUCache<String, Int>()
    #expect(cache.isEmpty)

    var evicted: [(String, Int)] = []
    #expect(cache.insert(1, forKey: "a", byteSize: 10, maxEntries: 2, maxBytes: 100) == 0)
    #expect(cache.insert(2, forKey: "b", byteSize: 10, maxEntries: 2, maxBytes: 100) == 0)
    #expect(cache.count == 2)
    #expect(cache.totalBytes == 20)

    // Peek does not change recency; get promotes "a" so "b" becomes LRU.
    #expect(cache.peek("b") == 2)
    #expect(cache.get("a") == 1)

    let count = cache.insert(3, forKey: "c", byteSize: 10, maxEntries: 2, maxBytes: 100) { k, v in
      evicted.append((k, v))
    }
    #expect(count == 1)
    #expect(evicted.count == 1)
    #expect(evicted[0].0 == "b" && evicted[0].1 == 2)
    #expect(cache.peek("b") == nil)
    #expect(cache.peek("a") == 1)
    #expect(cache.peek("c") == 3)

    // Byte-budget eviction preserves newly inserted key.
    let byteEvicted = cache.insert(4, forKey: "d", byteSize: 15, maxEntries: 10, maxBytes: 25) {
      k, v in
      evicted.append((k, v))
    }
    #expect(byteEvicted == 1)
    #expect(cache.totalBytes == 25)
    #expect(cache.removeValue(forKey: "c") == 3)
    #expect(cache.totalBytes == 15)
    #expect(cache.count == 1)

    cache.removeAll()
    #expect(cache.isEmpty)
    #expect(cache.totalBytes == 0)

    // Adversarial byte sizes near Int.max saturate without overflowing or trapping.
    _ = cache.insert(10, forKey: "huge1", byteSize: Int.max - 4, maxEntries: 4, maxBytes: Int.max)
    let evictedHuge = cache.insert(
      20, forKey: "huge2", byteSize: 100, maxEntries: 4, maxBytes: Int.max - 1
    )
    #expect(evictedHuge == 1)
    #expect(cache.count == 1)
    #expect(cache.peek("huge2") == 20)
    #expect(cache.totalBytes >= 0)
  }

  @Test("OSConditionLock synchronizes cross-thread wakeups and honors timeouts")
  func osConditionLockWakeAndTimeout() async {
    let ctx = ConditionSignalContext()
    let lock = ctx.lock

    // Timed wait with no signal returns false cleanly.
    let timedOut = lock.withLock {
      lock.wait(timeoutMilliseconds: 15) {
        !ctx.ready.withLock { $0 }
      }
    }
    #expect(!timedOut)

    // Background OS thread signals condition variable and wakes waiter without blocking the
    // cooperative thread pool on 4-vCPU CI hosts.
    #if os(WASI)
      lock.withLock {
        ctx.ready.withLock { $0 = true }
        lock.signal()
        lock.broadcast()
      }
      let alreadyReady = lock.withLock {
        lock.wait(timeoutMilliseconds: 15) {
          !ctx.ready.withLock { $0 }
        }
      }
      #expect(alreadyReady)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      #expect(spawnDelayedSignalThread(ctx))
      let woken = lock.withLock {
        lock.wait(timeoutMilliseconds: 2_000) {
          !ctx.ready.withLock { $0 }
        }
      }
      #expect(woken)
    #else
      let waiter = Task.detached {
        lock.withLock {
          lock.wait(timeoutMilliseconds: 2_000) {
            !ctx.ready.withLock { $0 }
          }
        }
      }
      try? await Task.sleep(for: .milliseconds(20))
      lock.withLock {
        ctx.ready.withLock { $0 = true }
        lock.broadcast()
      }
      let woken = await waiter.value
      #expect(woken)
    #endif
  }

  @Test("SerenaMath elementary Float and Double functions match reference identities")
  func serenaMathFunctions() {
    #expect(abs(SerenaMath.sin(Float(0))) < 1e-6)
    #expect(abs(SerenaMath.cos(Float(0)) - 1.0) < 1e-6)
    #expect(abs(SerenaMath.tan(Float(0))) < 1e-6)
    #expect(abs(SerenaMath.atan2(Float(1), Float(1)) - (.pi / 4.0)) < 1e-5)
    #expect(abs(SerenaMath.exp(Float(0)) - 1.0) < 1e-6)
    #expect(abs(SerenaMath.log(Float(1))) < 1e-6)
    #expect(abs(SerenaMath.log10(Float(100)) - 2.0) < 1e-5)
    #expect(abs(SerenaMath.pow(Float(2), Float(3)) - 8.0) < 1e-5)
    #expect(abs(SerenaMath.erf(Float(0))) < 1e-6)
    #expect(abs(SerenaMath.erf(Float(5)) - 1.0) < 1e-5)

    #expect(abs(SerenaMath.sin(0.0)) < 1e-12)
    #expect(abs(SerenaMath.cos(0.0) - 1.0) < 1e-12)
    #expect(abs(SerenaMath.tan(0.0)) < 1e-12)
    #expect(abs(SerenaMath.atan2(1.0, 1.0) - (.pi / 4.0)) < 1e-12)
    #expect(abs(SerenaMath.exp(0.0) - 1.0) < 1e-12)
    #expect(abs(SerenaMath.log(1.0)) < 1e-12)
    #expect(abs(SerenaMath.log10(1_000.0) - 3.0) < 1e-12)
    #expect(abs(SerenaMath.pow(2.0, 10.0) - 1_024.0) < 1e-12)
    #expect(abs(SerenaMath.erf(0.0)) < 1e-12)
    #expect(abs(SerenaMath.erf(6.0) - 1.0) < 1e-12)
  }

  @Test("BoundedFileIO reads regular files, detects missing/oversized, and rejects directories")
  func boundedFileIOChecks() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-core-b1-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let file = dir.appendingPathComponent("sample.bin")
    let payload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
    try Data(payload).write(to: file)

    #expect(try BoundedFileIO.readAll(at: file.path, maxBytes: 8) == payload)
    #expect(try BoundedFileIO.readAll(at: file.path, maxBytes: Int.max) == payload)
    #expect(throws: BoundedFileReadError.fileTooLarge(limit: 4, size: 8)) {
      try BoundedFileIO.readAll(at: file.path, maxBytes: 4)
    }
    #expect(throws: BoundedFileReadError.notFound) {
      try BoundedFileIO.readAll(at: dir.appendingPathComponent("missing.bin").path, maxBytes: 16)
    }
    #expect(throws: BoundedFileReadError.self) {
      try BoundedFileIO.readAll(at: dir.path, maxBytes: 16)
    }
    #expect(throws: BoundedFileReadError.invalidPath) {
      try BoundedFileIO.readAll(at: file.path + "\0suffix", maxBytes: 16)
    }
    #expect(throws: BoundedFileReadError.invalidPath) {
      try BoundedFileIO.readTail(at: file.path, maxBytes: -1)
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(WASILibc)
      #expect(throws: BoundedFileReadError.ioFailed(code: ENOTDIR)) {
        try BoundedFileIO.readAll(at: file.path + "/", maxBytes: 16)
      }
      #expect(BoundedFileReadError.ioFailed(code: ENOTDIR).isMissingPath)
    #endif

    let link = dir.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: file.lastPathComponent
    )
    #expect(try BoundedFileIO.readAll(at: link.path, maxBytes: 8) == payload)
    #expect(throws: BoundedFileReadError.notRegularFile) {
      try BoundedFileIO.readAll(at: link.path, maxBytes: 8, noFollow: true)
    }
    #expect(throws: BoundedFileReadError.notRegularFile) {
      try BoundedFileIO.readTail(at: link.path, maxBytes: 4, noFollow: true)
    }
  }

  @Test("Bounded tails seek over excess bytes, report truncation, and handle zero and Int.max")
  func boundedTails() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data().write(to: file)
    #expect(try BoundedFileIO.readAll(at: file.path, maxBytes: 0).isEmpty)
    let payload = [UInt8](repeating: 0, count: 65_536) + [1, 2, 3]
    try Data(payload).write(to: file)
    for limit in [0, 2, 65_536, 65_537, payload.count, Int.max] {
      let tail = try BoundedFileIO.readTail(at: file.path, maxBytes: limit)
      #expect(tail.bytes == Array(payload.suffix(limit)))
      #expect(tail.fileSize == Int64(payload.count))
      #expect(tail.truncated == (payload.count > limit))
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test("Atomic replacement sets mode 0600 and aborts before rename when chmod fails")
    func atomicReplacementPermissions() throws {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let temp = dir.appendingPathComponent("temp")
      let target = dir.appendingPathComponent("preferences")
      try Data([1]).write(to: temp)
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temp.path)
      #expect(CoreAtomicFileIO.atomicReplace(tempPath: temp.path, targetPath: target.path) == .ok)
      var info = stat()
      #expect(target.path.withCString { unsafe lstat($0, &info) } == 0)
      #expect(info.st_mode & 0o777 == 0o600)

      try FileManager.default.createSymbolicLink(
        atPath: temp.path, withDestinationPath: dir.appendingPathComponent("missing").path
      )
      let result = CoreAtomicFileIO.atomicReplace(tempPath: temp.path, targetPath: target.path)
      guard case .failed(operation: "chmod", reason: _) = result else {
        Issue.record("Expected chmod failure, got \(result)")
        return
      }
      #expect(try Data(contentsOf: target) == Data([1]))
    }
  #endif

  @Test("The identity reader rejects growth beyond the limit after the initial stat")
  func boundedIdentityRead() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data([1]).write(to: file)
    let result = CoreAtomicFileIO.loadRegularFileWithIdentity(
      at: file.path, maxFileBytes: 1, lookupCached: { _ -> Bool? in nil },
      onAfterInitialStat: { try? Data([1, 2]).write(to: file) }
    )
    #expect(result == nil)
  }
}

#if os(WASI)
  extension CorePrimitivesTests {
    @Test(
      "File reads reject a host FIFO without a writer",
      .enabled(if: SerenaConfiguration.environmentVariable("SERENA_WASI_TEST_FIFO") != nil)
    )
    func fileReadsRejectHostFIFO() throws {
      let path = try #require(SerenaConfiguration.environmentVariable("SERENA_WASI_TEST_FIFO"))
      #expect(throws: FileIOError.openFailed(path: path, errno: EINVAL)) {
        try POSIXFileIO.readBytes(at: path)
      }
      #expect(throws: BoundedFileReadError.notRegularFile) {
        try BoundedFileIO.readAll(at: path, maxBytes: 16)
      }
      #expect(throws: BoundedFileReadError.notRegularFile) {
        try BoundedFileIO.readTail(at: path, maxBytes: 16, noFollow: true)
      }
      let result = CoreAtomicFileIO.loadRegularFileWithIdentity(
        at: path, maxFileBytes: 16, lookupCached: { _ -> Bool? in nil }
      )
      #expect(result == nil)
    }
  }
#endif
