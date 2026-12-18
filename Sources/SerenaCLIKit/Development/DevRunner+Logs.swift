private import SerenaCore
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

#if !os(Windows) && !os(WASI)
  private import SystemPackage
#endif

/// A single child shares a bounded batch across both output streams. Flushes stay ordered
/// with appends, including the final drain after cancellation or a stream error.
@safe
internal final class DevLogBatch: Sendable {
  internal static let capacity = 64 * 1_024
  private let pending = Mutex<[UInt8]>([])
  private let packagePath: String

  internal init(packagePath: String) {
    self.packagePath = packagePath
  }

  internal func append(_ span: RawSpan) {
    span.withUnsafeBytes { raw in
      pending.withLock { bytes in
        var offset = 0
        while offset < raw.count {
          let count = min(raw.count - offset, Self.capacity - bytes.count)
          unsafe bytes.append(contentsOf: raw[offset..<(offset + count)])
          offset += count
          if bytes.count == Self.capacity { flush(&bytes) }
        }
      }
    }
  }

  private func flush(_ bytes: inout [UInt8]) {
    guard !bytes.isEmpty else { return }
    DevRunner.appendDevLogBytes(bytes, inPackagePath: packagePath)
    bytes.removeAll(keepingCapacity: true)
  }

  internal func withPeriodicFlush(_ body: () async -> Void) async {
    await withDiscardingTaskGroup { group in
      group.addTask { [self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
          pending.withLock { flush(&$0) }
        }
      }
      await body()
      group.cancelAll()
    }
    pending.withLock { flush(&$0) }
  }
}

#if !os(Windows) && !os(WASI)
  @safe
  private enum DevLogFile {
    /// Validate the descriptor we write, not a path snapshot. Never append to another
    /// file via a symlink or hard link. Only a full regular file needs rotation.
    static func appendIfFits(_ bytes: [UInt8], to path: String, limit: Int) throws -> Bool {
      let fd = try FileDescriptor.open(
        FilePath(path), .writeOnly,
        options: [.create, .append, .noFollow, .nonBlocking, .closeOnExec],
        permissions: .ownerReadWrite
      )
      defer { try? fd.close() }
      var metadata = stat()
      guard unsafe fstat(fd.rawValue, &metadata) == 0,
        (UInt32(metadata.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
        metadata.st_nlink == 1, metadata.st_size >= 0
      else { throw BoundedFileReadError.notRegularFile }
      guard metadata.st_size <= Int64(limit - bytes.count) else { return false }
      try fd.writeAll(bytes)
      return true
    }
  }
#endif

/// Tail snapshot of `<packagePath>/.serena/dev.log`.
package struct DevLogTail: Sendable, Equatable {
  package let logPath: String
  package let exists: Bool
  package let lines: [String]
  package let truncated: Bool

  package init(logPath: String, exists: Bool, lines: [String], truncated: Bool) {
    self.logPath = logPath
    self.exists = exists
    self.lines = lines
    self.truncated = truncated
  }
}

extension DevRunner {
  /// Maximum retained byte size for `<packagePath>/.serena/dev.log` before tail rotation.
  package static let maxDevLogBytes: Int = 1_048_576
  private static let devLogLock = Mutex<Void>(())

  /// Returns `<packagePath>/.serena/dev.log`.
  package static func devLogFilePath(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(
      Self.serenaStateDirectory(forPackagePath: packagePath),
      "dev.log"
    )
  }

  /// Appends a timestamped structured log line into `<packagePath>/.serena/dev.log` with
  /// bounded size rotation (`maxDevLogBytes`).
  package static func appendDevLogLine(
    _ message: String,
    source: String = "dev",
    inPackagePath packagePath: String
  ) {
    let ts = Int64(Date().timeIntervalSince1970)
    let clean = message.hasSuffix("\n") ? message : "\(message)\n"
    Self.appendDevLogBytes(Array("[\(ts)][\(source)] \(clean)".utf8), inPackagePath: packagePath)
  }

  /// Append in place when possible. Rotation and the portable fallback replace the file
  /// atomically, reading only the bounded tail that could fit alongside the new bytes.
  package static func appendDevLogBytes(_ bytes: [UInt8], inPackagePath packagePath: String) {
    guard !bytes.isEmpty, POSIXFileIO.isValidPath(packagePath) else { return }
    Self.devLogLock.withLock { _ in
      let stateDir = Self.serenaStateDirectory(forPackagePath: packagePath)
      try? PackageFileSystem.createDirectory(at: stateDir)
      let path = Self.devLogFilePath(forPackagePath: packagePath)
      let limit = Self.maxDevLogBytes
      var combined: [UInt8]
      var rotate = bytes.count > limit
      do {
        #if !os(Windows) && !os(WASI)
          if try DevLogFile.appendIfFits(bytes, to: path, limit: limit) { return }
        #endif
        let existing = try BoundedFileIO.readTail(
          at: path, maxBytes: max(0, limit - bytes.count), noFollow: true
        )
        combined = existing.bytes
        rotate = rotate || existing.truncated
      } catch BoundedFileReadError.notFound {
        combined = []
      } catch {
        return
      }
      combined.append(contentsOf: bytes.suffix(limit))
      if rotate {
        var tail = combined.suffix(limit / 2)
        if let newline = tail.firstIndex(of: 0x0A), newline + 1 < tail.endIndex {
          tail = tail[(newline + 1)...]
        }
        combined = Array(tail)
      }
      try? POSIXFileIO.writeBytes(combined, to: path)
    }
  }

  /// Reads the trailing `maxLines` (clamped `1...2000`) from `logPath` via a non-blocking
  /// `lseek`-bounded regular-file read, never hanging on FIFOs or loading oversized logs into RAM.
  package static func readDevLogTail(
    at logPath: String,
    maxLines: Int = 100
  ) -> DevLogTail {
    let clampedLines = min(max(maxLines, 1), 2_000)
    let tail: (bytes: [UInt8], fileSize: Int64, truncated: Bool)
    do {
      tail = try BoundedFileIO.readTail(
        at: logPath, maxBytes: Self.maxDevLogBytes, noFollow: true
      )
    } catch {
      return DevLogTail(logPath: logPath, exists: false, lines: [], truncated: false)
    }
    var slice = tail.bytes[...]
    if tail.truncated, let firstNewline = slice.firstIndex(of: 0x0A),
      slice.index(after: firstNewline) < slice.endIndex
    {
      slice = slice[slice.index(after: firstNewline)...]
    }
    var allLines = slice.split(separator: 0x0A, omittingEmptySubsequences: false).map { line in
      String(decoding: line.last == 0x0D ? line.dropLast() : line, as: UTF8.self)
    }
    if allLines.last == "" {
      allLines.removeLast()
    }
    let truncated = tail.truncated || allLines.count > clampedLines
    let trailing =
      allLines.count > clampedLines ? Array(allLines.suffix(clampedLines)) : allLines
    return DevLogTail(logPath: logPath, exists: true, lines: trailing, truncated: truncated)
  }

  /// Reads the trailing `maxLines` from `<packagePath>/.serena/dev.log`.
  package static func readDevLogTail(
    inPackagePath packagePath: String,
    maxLines: Int = 100
  ) -> DevLogTail {
    Self.readDevLogTail(
      at: Self.devLogFilePath(forPackagePath: packagePath),
      maxLines: maxLines
    )
  }

  /// Updates `status`, `lastBuildStatus`, and `updatedAt` in `<packagePath>/.serena/`
  /// `dev-session.json` when a session file exists.
  internal static func updateSessionState(
    inPackagePath packagePath: String,
    status: String,
    lastBuildStatus: String? = nil
  ) {
    guard var current = try? Self.readDevSession(inPackagePath: packagePath) else { return }
    current.status = status
    if let lastBuildStatus {
      current.lastBuildStatus = lastBuildStatus
    }
    current.updatedAt = Int64(Date().timeIntervalSince1970)
    _ = try? Self.writeDevSession(current, inPackagePath: packagePath)
  }

  internal static func buildDebugProduct(
    packagePath: String,
    productName: String,
    traits: [String],
    disableDefaultTraits: Bool
  ) async throws(PackageError) -> String {
    let (buildArgs, showPathArgs) = Self.debugBuildArguments(
      packagePath: packagePath,
      productName: productName,
      traits: traits,
      disableDefaultTraits: disableDefaultTraits
    )
    _ = try await PackageCommandRunner.run("swift", arguments: buildArgs)
    let binOut = try await PackageCommandRunner.run("swift", arguments: showPathArgs)
    let binDir = binOut.stdout.trimmingASCIIWhitespace()
    #if os(Windows)
      let execName =
        productName.lowercased().hasSuffix(".exe") ? productName : "\(productName).exe"
    #else
      let execName = productName
    #endif
    let binaryPath = PackageFileSystem.joinPath(binDir, execName)
    guard PackageFileSystem.isRegularFile(at: binaryPath) else {
      throw .binaryNotFound(path: binaryPath)
    }
    return binaryPath
  }
}
