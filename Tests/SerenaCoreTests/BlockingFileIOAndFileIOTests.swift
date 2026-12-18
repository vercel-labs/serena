import Synchronization
import Testing

@testable import SerenaCore

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("FileIO & BlockingFileIO")
struct BlockingFileIOAndFileIOTests {
  private enum SampleFailure: Error, Equatable {
    case expected
  }

  #if canImport(Dispatch)
    private final class AdmissionGate: Sendable {
      private let condition = OSConditionLock()
      private let entered = Mutex(false)
      private let opened = Mutex(false)

      var hasEntered: Bool { entered.withLock { $0 } }

      func wait() {
        _ = condition.withLock {
          entered.withLock { $0 = true }
          return condition.wait(timeoutMilliseconds: 10_000) {
            !opened.withLock { $0 }
          }
        }
      }

      func open() {
        condition.withLock {
          opened.withLock { $0 = true }
          condition.broadcast()
        }
      }
    }

    private func waitUntil(
      sourceLocation: SourceLocation = #_sourceLocation,
      _ condition: () -> Bool
    ) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(10))
      while !condition() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
      }
      try #require(condition(), sourceLocation: sourceLocation)
    }
  #endif

  @Test("POSIXFileIO writes, overwrites, reads, stats, and removes files cleanly")
  func fileIORoundTripAndErrors() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-core-fileio-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let binPath = dir.appendingPathComponent("payload.bin").path
    let firstBytes: [UInt8] = [0x00, 0x01, 0x7F, 0x80, 0xFF]
    try POSIXFileIO.writeBytes(firstBytes, to: binPath)
    #expect(POSIXFileIO.fileExists(at: binPath))
    #expect(try POSIXFileIO.readBytes(at: binPath) == firstBytes)

    let replacement: [UInt8] = [0x42, 0x43]
    try POSIXFileIO.writeBytes(replacement, to: binPath)
    #expect(try POSIXFileIO.readBytes(at: binPath) == replacement)
    let stat = try #require(POSIXFileIO.fileStat(at: binPath))
    #expect(stat.size == Int64(replacement.count))

    let utf8Path = dir.appendingPathComponent("hello.txt").path
    try POSIXFileIO.writeUTF8("hello-serena-wasi", to: utf8Path)
    #expect(try POSIXFileIO.readUTF8(at: utf8Path) == "hello-serena-wasi")

    #expect(throws: FileIOError.invalidPath(path: "")) {
      try POSIXFileIO.writeBytes([1], to: "")
    }
    #expect(throws: FileIOError.invalidPath(path: "bad\0path")) {
      try POSIXFileIO.readBytes(at: "bad\0path")
    }
    #expect(POSIXFileIO.removeIfExists(at: binPath))
    #expect(!POSIXFileIO.fileExists(at: binPath))
    #expect(!POSIXFileIO.removeIfExists(at: binPath))
  }

  @Test("CoreAtomicFileIO.loadRegularFileWithIdentity returns read bytes and supports cache hits")
  func identityReadAndCacheHit() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-core-identity-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let filePath = dir.appendingPathComponent("item.bin").path
    let payload: [UInt8] = [10, 20, 30, 40]
    try POSIXFileIO.writeBytes(payload, to: filePath)

    let first = CoreAtomicFileIO.loadRegularFileWithIdentity(
      at: filePath,
      maxFileBytes: 64,
      lookupCached: { _ -> String? in nil }
    )
    guard case .read(let bytes, let metaBefore, let metaAfter) = first else {
      Issue.record("Expected .read outcome, got \(String(describing: first))")
      return
    }
    #expect(bytes == payload)
    #expect(metaBefore.fileSize == UInt64(payload.count))
    #expect(metaAfter == metaBefore)

    let second = CoreAtomicFileIO.loadRegularFileWithIdentity(
      at: filePath,
      maxFileBytes: 64,
      lookupCached: { identity in identity == metaBefore ? "cached-hit" : nil }
    )
    guard case .cached(let value) = second else {
      Issue.record("Expected .cached outcome, got \(String(describing: second))")
      return
    }
    #expect(value == "cached-hit")
  }

  @Test("BlockingFileIO.run returns values, propagates errors, and restores permits")
  func blockingFileIOBasicAndErrors() async throws {
    let pool = BlockingFileIO(limit: 2)
    let value = try await pool.run { 40 + 2 }
    #expect(value == 42)
    #expect(pool.availableCount == 2)
    #expect(pool.pendingCount == 0)

    await #expect(throws: SampleFailure.expected) {
      let _: Int = try await pool.run { throw SampleFailure.expected }
    }
    #expect(pool.availableCount == 2)
    #expect(pool.pendingCount == 0)
  }

  @Test("BlockingFileIO.run respects pre-cancellation and queued cancellation without permit leaks")
  func blockingFileIOCancellationAndAdmission() async throws {
    let pool = BlockingFileIO(limit: 1)

    // Pre-cancelled task enters pool.run while cancelled, skips work, and leaks no permit.
    let ranCancelled = Mutex(false)
    let preCancelled = Task<Int, any Error> {
      while !Task.isCancelled {
        await Task.yield()
      }
      return try await pool.run {
        ranCancelled.withLock { $0 = true }
        return 1
      }
    }
    preCancelled.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await preCancelled.value
    }
    #expect(!ranCancelled.withLock { $0 })
    #expect(pool.availableCount == 1)
    #expect(pool.pendingCount == 0)

    // Keep the worker occupied while both waiters enter the queue.
    #if canImport(Dispatch)
      let gate = AdmissionGate()
      defer { gate.open() }
      let holder = Task { try await pool.run { gate.wait() } }
      try await waitUntil { gate.hasEntered }
    #else
      let holder = Task { try await pool.run {} }
    #endif
    let queued = Task { try await pool.run { 2 } }
    let follower = Task { try await pool.run { 3 } }
    #if canImport(Dispatch)
      try await waitUntil { pool.pendingCount == 2 }
    #else
      await Task.yield()
      try #require(pool.pendingCount == 2)
    #endif
    queued.cancel()
    #expect(pool.pendingCount == 1)
    holder.cancel()
    await #expect(throws: CancellationError.self) { _ = try await queued.value }
    await #expect(throws: CancellationError.self) { try await holder.value }
    #if canImport(Dispatch)
      // A cancelled caller returns promptly. Its worker holds the permit until the work ends.
      #expect(pool.availableCount == 0)
      #expect(pool.pendingCount == 1)
      gate.open()
    #endif
    #expect(try await follower.value == 3)
    #expect(pool.availableCount == 1)
    #expect(pool.pendingCount == 0)

    // Follow-up work acquires immediately after cancellations settle.
    #expect(try await pool.run { 99 } == 99)
    #expect(pool.availableCount == 1)
    #expect(pool.pendingCount == 0)
  }

  @Test("BlockingFileIO compacts long queues mid-drain and releases oversized backing capacity")
  func blockingFileIOQueueCompactionAndCapacityDrain() async throws {
    let pool = BlockingFileIO(limit: 1)
    let total = 80
    let cancelled: Set<Int> = [10, 25, 40, 55, 70]
    let order = Mutex<[Int]>([])
    let tasks = try await enqueueCompactionBatch(
      pool: pool, total: total, cancelled: cancelled
    ) { index in
      order.withLock { $0.append(index) }
    }

    let expected = (0..<total).filter { !cancelled.contains($0) }
    for index in expected {
      #expect(try await tasks[index].value == index)
    }
    #expect(order.withLock { $0 } == expected)
    #expect(pool.availableCount == 1)
    #expect(pool.pendingCount == 0)
    #expect(pool.pendingCapacity == 0)
    #expect(try await pool.run { 999 } == 999)
  }

  private func enqueueCompactionBatch(
    pool: BlockingFileIO,
    total: Int,
    cancelled: Set<Int>,
    record: @escaping @Sendable (Int) -> Void
  ) async throws -> [Task<Int, any Error>] {
    var tasks: [Task<Int, any Error>] = []
    tasks.reserveCapacity(total)
    #if canImport(Dispatch)
      let gate = AdmissionGate()
      defer { gate.open() }
      tasks.append(
        Task {
          try await pool.run {
            gate.wait()
            record(0)
            return 0
          }
        })
      try await waitUntil { gate.hasEntered }
      for index in 1..<total {
        tasks.append(
          Task {
            try await pool.run {
              record(index)
              return index
            }
          })
        try await waitUntil { pool.pendingCount == index }
      }
      #expect(pool.pendingCapacity >= total - 1)
      for index in cancelled.sorted() {
        tasks[index].cancel()
        await #expect(throws: CancellationError.self) { _ = try await tasks[index].value }
      }
      #expect(pool.pendingCount == total - 1 - cancelled.count)
      gate.open()
    #else
      for index in 0..<total {
        tasks.append(
          Task {
            try await pool.run {
              record(index)
              return index
            }
          })
      }
      await Task.yield()
      #if os(WASI)
        #expect(pool.pendingCount == total - 1)
        #expect(pool.pendingCapacity >= total - 1)
      #endif
      for index in cancelled.sorted() {
        tasks[index].cancel()
      }
      #if os(WASI)
        #expect(pool.pendingCount == total - 1 - cancelled.count)
      #endif
      for index in cancelled.sorted() {
        do {
          _ = try await tasks[index].value
          #if os(WASI)
            Issue.record("Expected queued task \(index) to throw CancellationError")
          #endif
        } catch is CancellationError {}
      }
    #endif
    return tasks
  }
}

extension BlockingFileIOAndFileIOTests {
  #if !os(Windows)
    @Test("Writing through a symbolic link replaces the link and preserves its target")
    func writeReplacesSymbolicLink() throws {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("serena-symlink-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }

      let original = dir.appendingPathComponent("original")
      let link = dir.appendingPathComponent("link")
      try POSIXFileIO.writeUTF8("original", to: original.path)
      try FileManager.default.createSymbolicLink(
        atPath: link.path, withDestinationPath: original.lastPathComponent)
      let bytes = [UInt8](repeating: 0xA5, count: 128 * 1024 + 7)
      try POSIXFileIO.writeBytes(bytes, to: link.path)
      #expect(try POSIXFileIO.readUTF8(at: original.path) == "original")
      #expect(try POSIXFileIO.readBytes(at: link.path) == bytes)
      try POSIXFileIO.writeBytes([], to: link.path)
      #expect(try POSIXFileIO.readBytes(at: link.path).isEmpty)
    }

    #if os(WASI)
      @Test(
        "Writing a hard link preserves the other name's data",
        .enabled(if: SerenaConfiguration.environmentVariable("SERENA_WASI_TEST_DIR") != nil)
      )
    #else
      @Test("Writing a hard link preserves the other name's data")
    #endif
    func writeReplacesHardLink() throws {
      #if os(WASI)
        // WasmKit requires the host to create the hard link before starting the guest.
        let path = try #require(SerenaConfiguration.environmentVariable("SERENA_WASI_TEST_DIR"))
        let dir = URL(fileURLWithPath: path, isDirectory: true)
      #else
        let dir = FileManager.default.temporaryDirectory
          .appendingPathComponent("serena-hardlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
      #endif
      let original = dir.appendingPathComponent("serena-hardlink-original").path
      let link = dir.appendingPathComponent("serena-hardlink-destination").path
      #if !os(WASI)
        try POSIXFileIO.writeUTF8("original", to: original)
        try FileManager.default.linkItem(atPath: original, toPath: link)
      #endif
      #expect(try POSIXFileIO.readUTF8(at: link) == "original")
      try POSIXFileIO.writeUTF8("replacement", to: link)
      #expect(try POSIXFileIO.readUTF8(at: original) == "original")
      #expect(try POSIXFileIO.readUTF8(at: link) == "replacement")
    }
  #endif

  @Test("Failed replacements keep the destination and remove temporary files")
  func failedReplacementPreservesDestination() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-replace-\(UUID().uuidString)", isDirectory: true)
    let subdirectory = dir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let file = subdirectory.appendingPathComponent("file").path
    let missing = dir.appendingPathComponent("missing").path
    try POSIXFileIO.writeUTF8("original", to: file)
    let result = CoreAtomicFileIO.atomicReplace(
      tempPath: missing, targetPath: file, restrictPermissions: false)
    #expect(result != .ok)
    #expect(try POSIXFileIO.readUTF8(at: file) == "original")
    CoreAtomicFileIO.renameReplacingBestEffort(from: missing, to: file)
    #expect(try POSIXFileIO.readUTF8(at: file) == "original")
    #expect(throws: FileIOError.self) {
      try POSIXFileIO.writeUTF8("replacement", to: subdirectory.path)
    }
    #expect(try POSIXFileIO.readUTF8(at: file) == "original")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["folder"])
  }
}
