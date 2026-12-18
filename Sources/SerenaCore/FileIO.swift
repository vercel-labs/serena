#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if canImport(WASILibc)
  private import WASILibc
#endif

/// Typed errors thrown by `POSIXFileIO` on file open, read, write, path, or UTF-8 decode failures.
public enum FileIOError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidPath(path: String)
  case openFailed(path: String, errno: Int32)
  case readFailed(path: String, errno: Int32)
  case writeFailed(path: String, errno: Int32)
  case invalidUTF8(path: String)
  case unsupportedPlatform

  public var description: String {
    switch self {
    case .invalidPath(let path):
      return "Invalid file path '\(path)' (empty or contains embedded NUL byte)"
    case .openFailed(let path, let code):
      return "Failed to open '\(path)' (errno: \(code))"
    case .readFailed(let path, let code):
      return "Failed to read '\(path)' (errno: \(code))"
    case .writeFailed(let path, let code):
      return "Failed to write '\(path)' (errno: \(code))"
    case .invalidUTF8(let path):
      return "File '\(path)' is not valid UTF-8"
    case .unsupportedPlatform:
      return "POSIXFileIO is unavailable on this platform"
    }
  }
}

/// Snapshot of file modification metadata returned by `POSIXFileIO.fileStat(at:)`.
@frozen
package struct POSIXFileStat: BitwiseCopyable, Sendable, Equatable {
  package let modificationTime: Double
  package let size: Int64
  package let device: UInt64?
  package let fileNumber: UInt64?
}

/// Cross-platform file I/O helpers.
package enum POSIXFileIO {
  /// Returns `true` when `path` is non-empty and free of embedded NUL bytes.
  package static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }

  /// Reads all bytes from the file at `path`.
  package static func readBytes(at path: String) throws(FileIOError) -> [UInt8] {
    #if canImport(WASILibc)
      // The cooperative executor must reject FIFOs even when there is no caller-supplied cap.
      do {
        return try BoundedFileIO.readAll(at: path, maxBytes: .max)
      } catch {
        switch error {
        case .invalidPath: throw .invalidPath(path: path)
        case .notFound: throw .openFailed(path: path, errno: ENOENT)
        case .notRegularFile: throw .openFailed(path: path, errno: EINVAL)
        case .fileTooLarge: throw .readFailed(path: path, errno: EFBIG)
        case .ioFailed(let code): throw .openFailed(path: path, errno: code)
        }
      }
    #else
      guard Self.isValidPath(path) else {
        throw .invalidPath(path: path)
      }
      do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return Array(data)
      } catch {
        throw .openFailed(path: path, errno: Self.errorCode(from: error))
      }
    #endif
  }

  /// Reads and validates a UTF-8 text file at `path`.
  package static func readUTF8(at path: String) throws(FileIOError) -> String {
    let bytes = try Self.readBytes(at: path)
    guard let text = String(validating: bytes, as: UTF8.self) else {
      throw .invalidUTF8(path: path)
    }
    return text
  }

  /// Atomically creates or replaces the file at `path` with `bytes`.
  package static func writeBytes(_ bytes: [UInt8], to path: String) throws(FileIOError) {
    guard Self.isValidPath(path) else {
      throw .invalidPath(path: path)
    }
    #if canImport(WASILibc)
      try CoreAtomicFileIO.writeWASI(bytes, to: path)
    #else
      do {
        try Data(bytes).write(to: URL(fileURLWithPath: path), options: .atomic)
      } catch {
        throw .writeFailed(path: path, errno: Self.errorCode(from: error))
      }
    #endif
  }

  /// Atomically creates or replaces the file at `path` with UTF-8 `text`.
  package static func writeUTF8(_ text: String, to path: String) throws(FileIOError) {
    try Self.writeBytes(Array(text.utf8), to: path)
  }

  /// Returns `true` if a filesystem entry exists at `path`.
  package static func fileExists(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    return FileManager.default.fileExists(atPath: path)
  }

  /// Returns `true` if `path` resolves to an existing executable regular file.
  package static func isExecutableFile(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    guard
      let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
      (attrs[.type] as? FileAttributeType) == .typeRegular
    else {
      return false
    }
    #if os(Windows)
      let lower = resolved.lowercasedASCII()
      return lower.hasSuffix(".exe") || lower.hasSuffix(".bat")
        || lower.hasSuffix(".cmd") || lower.hasSuffix(".com")
    #else
      return FileManager.default.isExecutableFile(atPath: resolved)
    #endif
  }

  /// Returns high-resolution modification time (seconds since Unix epoch) and byte size.
  package static func fileStat(at path: String) -> POSIXFileStat? {
    guard Self.isValidPath(path) else {
      return nil
    }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else {
      return nil
    }
    guard (attrs[.type] as? FileAttributeType) != .typeSymbolicLink else {
      return nil
    }
    guard let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 else {
      return nil
    }
    return POSIXFileStat(
      modificationTime: mtime,
      size: Self.extractInt64(attrs[.size]) ?? 0,
      device: Self.identityBits(attrs[.systemNumber]),
      fileNumber: Self.identityBits(attrs[.systemFileNumber])
    )
  }

  private static func identityBits(_ raw: Any?) -> UInt64? {
    if let value = raw as? any BinaryInteger { return UInt64(truncatingIfNeeded: value) }
    if let value = raw as? UInt64 { return value }
    if let value = raw as? Int64 { return UInt64(bitPattern: value) }
    return nil
  }

  /// Returns the file's modification timestamp in seconds since Unix epoch, or `nil` if absent.
  package static func modificationTime(at path: String) -> Double? {
    Self.fileStat(at: path)?.modificationTime
  }

  /// Removes the entry at `path` if it exists; returns `true` when an entry was removed.
  @discardableResult
  package static func removeIfExists(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    guard (try? FileManager.default.attributesOfItem(atPath: path)) != nil else {
      return false
    }
    do {
      try FileManager.default.removeItem(atPath: path)
      return true
    } catch {
      return false
    }
  }

  /// Returns the platform temporary directory path without a trailing separator
  /// (except drive roots), honoring `TMPDIR`, `TEMP`, and `TMP`.
  package static var temporaryDirectory: String {
    var path = FileManager.default.temporaryDirectory.standardizedFileURL.path
    while path.count > 1 && (path.hasSuffix("/") || path.hasSuffix("\\")) {
      #if os(Windows)
        if path.count == 3 && path.utf8.dropFirst().first == 0x3A {
          break
        }
      #endif
      path.removeLast()
    }
    return path
  }

  package static func extractInt64(_ raw: Any?) -> Int64? {
    if let value = raw as? any BinaryInteger {
      return Int64(clamping: value)
    }
    if let value = raw as? Int64 {
      return value
    }
    if let value = raw as? UInt64 {
      return Int64(clamping: value)
    }
    if let value = raw as? Int {
      return Int64(value)
    }
    if let value = raw as? UInt {
      return Int64(value)
    }
    return nil
  }

  private static func errorCode(from error: any Error) -> Int32 {
    if let cocoa = error as? CocoaError {
      return Int32(cocoa.code.rawValue)
    }
    return -1
  }
}
