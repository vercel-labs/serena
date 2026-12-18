#if !os(WASI) && canImport(SystemPackage)
  internal import SystemPackage
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(WASILibc)
  private import WASILibc
#elseif os(Windows)
  private import WinSDK
#endif

/// Typed errors thrown by `BoundedFileIO` when validating or reading local files safely.
package enum BoundedFileReadError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidPath
  case notFound
  case notRegularFile
  case fileTooLarge(limit: Int, size: Int64)
  case ioFailed(code: Int32)

  /// A missing path component also means there is no preferences file to quarantine.
  package var isMissingPath: Bool {
    if self == .notFound { return true }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return self == .ioFailed(code: ENOTDIR)
    #elseif canImport(WASILibc)
      return self == .ioFailed(code: ENOTDIR)
    #else
      return false
    #endif
  }

  package var description: String {
    switch self {
    case .invalidPath:
      return "Invalid file path (empty or contains NUL byte)"
    case .notFound:
      return "File not found"
    case .notRegularFile:
      return
        "Path must refer to a regular file (FIFOs, directories, devices, and disallowed symlinks "
        + "are rejected)"
    case .fileTooLarge(let limit, _):
      return "File exceeds maximum allowed size (\(limit) bytes)"
    case .ioFailed(let code):
      return "File I/O failed (code: \(code))"
    }
  }
}

/// Bounded, non-blocking regular-file reads. Validation, seeking and reading all use the
/// same descriptor or handle. `noFollow` applies to the final path component.
@safe
package enum BoundedFileIO {
  /// Reads through EOF, rejecting oversized files even if they grow after the initial stat.
  package static func readAll(
    at path: String,
    maxBytes: Int,
    noFollow: Bool = false
  ) throws(BoundedFileReadError) -> [UInt8] {
    try read(at: path, maxBytes: maxBytes, noFollow: noFollow, tail: false).bytes
  }

  /// Seeks to the trailing `maxBytes` and reports the original size and any truncation.
  package static func readTail(
    at path: String,
    maxBytes: Int,
    noFollow: Bool = false
  ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
    try read(at: path, maxBytes: maxBytes, noFollow: noFollow, tail: true)
  }

  private static func read(
    at path: String,
    maxBytes: Int,
    noFollow: Bool,
    tail: Bool
  ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
    guard POSIXFileIO.isValidPath(path), maxBytes >= 0 else { throw .invalidPath }
    #if os(Windows)
      let handle = try unsafe openWindows(path: path, noFollow: noFollow)
      defer { _ = unsafe CloseHandle(handle) }
      let fileSize = try unsafe statRegularWindows(handle: handle, noFollow: noFollow)
      let offset = try startOffset(fileSize: fileSize, maxBytes: maxBytes, tail: tail)
      if offset > 0 {
        var distance = LARGE_INTEGER()
        unsafe distance.QuadPart = offset
        guard unsafe SetFilePointerEx(handle, distance, nil, DWORD(FILE_BEGIN)) else {
          throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
        }
      }
      return try readChunks(fileSize: fileSize, maxBytes: maxBytes, tail: tail) {
        scratch, count throws(BoundedFileReadError) in
        var bytesRead: DWORD = 0
        let ok: Bool = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return false }
          return unsafe ReadFile(handle, base, DWORD(count), &bytesRead, nil)
        }
        guard ok else { throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError())) }
        return Int(bytesRead)
      }
    #elseif !os(WASI) && canImport(SystemPackage)
      let fd = try openPOSIX(path: path, noFollow: noFollow)
      defer { try? fd.close() }
      var st = stat()
      guard unsafe fstat(fd.rawValue, &st) == 0 else { throw .ioFailed(code: errno) }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
        throw .notRegularFile
      }
      return try readPOSIX(
        fd: fd, fileSize: max(Int64(st.st_size), 0), maxBytes: maxBytes, tail: tail
      )
    #elseif canImport(WASILibc)
      let fd = try openWASI(path: path, noFollow: noFollow)
      defer { _ = close(fd) }
      var st = stat()
      guard unsafe fstat(fd, &st) == 0 else { throw .ioFailed(code: errno) }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
        throw .notRegularFile
      }
      return try readWASI(
        fd: fd, fileSize: max(Int64(st.st_size), 0), maxBytes: maxBytes, tail: tail
      )
    #else
      throw .ioFailed(code: -1)
    #endif
  }

  private static func startOffset(
    fileSize: Int64, maxBytes: Int, tail: Bool
  ) throws(BoundedFileReadError) -> Int64 {
    guard fileSize > Int64(maxBytes) else { return 0 }
    guard tail else { throw .fileTooLarge(limit: maxBytes, size: fileSize) }
    return fileSize - Int64(maxBytes)
  }

  private static func readChunks(
    fileSize: Int64,
    maxBytes: Int,
    tail: Bool,
    next: (inout [UInt8], Int) throws(BoundedFileReadError) -> Int
  ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
    var out: [UInt8] = []
    out.reserveCapacity(min(Int(clamping: fileSize), maxBytes, 1_048_576))
    let chunkBytes = min(maxBytes, 65_535) + 1
    var scratch = [UInt8](repeating: 0, count: chunkBytes)
    while true {
      let remaining = maxBytes - out.count
      // Probe one byte beyond the cap without overflowing when maxBytes == Int.max.
      let count = try next(&scratch, min(remaining, chunkBytes - 1) + 1)
      if count == 0 { return (out, fileSize, fileSize > Int64(maxBytes)) }
      if count > remaining {
        guard tail else {
          throw .fileTooLarge(limit: maxBytes, size: Int64(out.count) + Int64(count))
        }
        out.append(contentsOf: scratch.prefix(remaining))
        return (out, fileSize, true)
      }
      out.append(contentsOf: scratch.prefix(count))
    }
  }

  #if os(Windows)
    private static func openWindows(
      path: String,
      noFollow: Bool
    ) throws(BoundedFileReadError) -> HANDLE {
      let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
      let flags = noFollow ? DWORD(FILE_FLAG_OPEN_REPARSE_POINT) : DWORD(FILE_ATTRIBUTE_NORMAL)
      let raw = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe CreateFileW(
          wide, DWORD(GENERIC_READ), share, nil, DWORD(OPEN_EXISTING), flags, nil
        )
      }
      guard let handle = unsafe raw, unsafe handle != INVALID_HANDLE_VALUE else {
        let code = GetLastError()
        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) {
          throw .notFound
        }
        throw .ioFailed(code: Int32(truncatingIfNeeded: code))
      }
      return unsafe handle
    }

    private static func statRegularWindows(
      handle: HANDLE,
      noFollow: Bool
    ) throws(BoundedFileReadError) -> Int64 {
      guard unsafe GetFileType(handle) == DWORD(FILE_TYPE_DISK) else {
        throw .notRegularFile
      }
      var info = BY_HANDLE_FILE_INFORMATION()
      guard unsafe GetFileInformationByHandle(handle, &info) else {
        throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
      }
      if (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
        throw .notRegularFile
      }
      if noFollow && (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0 {
        throw .notRegularFile
      }
      var size = LARGE_INTEGER()
      guard unsafe GetFileSizeEx(handle, &size) else {
        throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
      }
      return max(unsafe size.QuadPart, 0)
    }

  #elseif !os(WASI) && canImport(SystemPackage)
    /// The identity cache performs its own before/after stat on this descriptor.
    internal static func openPOSIX(
      path: String, noFollow: Bool
    ) throws(BoundedFileReadError) -> FileDescriptor {
      var options: FileDescriptor.OpenOptions = [.nonBlocking, .closeOnExec]
      if noFollow { options.insert(.noFollow) }
      // FilePath strips trailing separators. Preserve the caller's directory requirement.
      if path.hasSuffix("/") { options.insert(.directory) }
      do {
        return try FileDescriptor.open(FilePath(path), .readOnly, options: options)
      } catch let error as Errno {
        switch error {
        case .noSuchFileOrDirectory: throw .notFound
        case .isDirectory, .noSuchAddressOrDevice, .tooManySymbolicLinkLevels:
          throw .notRegularFile
        default: throw .ioFailed(code: error.rawValue)
        }
      } catch {
        throw .ioFailed(code: -1)
      }
    }

    internal static func readPOSIX(
      fd: FileDescriptor, fileSize: Int64, maxBytes: Int, tail: Bool
    ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
      let offset = try startOffset(fileSize: fileSize, maxBytes: maxBytes, tail: tail)
      if offset > 0 {
        do {
          try fd.seek(offset: offset, from: .start)
        } catch {
          throw .ioFailed(code: (error as? Errno)?.rawValue ?? -1)
        }
      }
      return try readChunks(fileSize: fileSize, maxBytes: maxBytes, tail: tail) {
        scratch, count throws(BoundedFileReadError) in
        do {
          return try scratch.withUnsafeMutableBytes { raw in
            let slice = unsafe UnsafeMutableRawBufferPointer(start: raw.baseAddress, count: count)
            return try unsafe fd.read(into: slice)
          }
        } catch {
          throw .ioFailed(code: (error as? Errno)?.rawValue ?? -1)
        }
      }
    }

  #elseif canImport(WASILibc)
    internal static func openWASI(
      path: String, noFollow: Bool
    ) throws(BoundedFileReadError) -> Int32 {
      var flags = O_RDONLY | O_NONBLOCK
      if noFollow { flags |= O_NOFOLLOW }
      if path.hasSuffix("/") { flags |= O_DIRECTORY }
      while true {
        // Some WASI hosts block opening a FIFO even with O_NONBLOCK. Screen the path
        // before opening and keep the caller's fstat in case the path changes.
        var info = stat()
        let status = path.withCString { cPath in
          if noFollow { return unsafe lstat(cPath, &info) }
          return unsafe stat(cPath, &info)
        }
        if status == 0 {
          guard (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            throw .notRegularFile
          }
          let fd = path.withCString { unsafe open($0, flags) }
          if fd >= 0 { return fd }
        }
        let code = errno
        if code == EINTR { continue }
        switch code {
        case ENOENT: throw .notFound
        case EISDIR, ENXIO, ELOOP: throw .notRegularFile
        default: throw .ioFailed(code: code)
        }
      }
    }

    internal static func readWASI(
      fd: Int32, fileSize: Int64, maxBytes: Int, tail: Bool
    ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
      let offset = try startOffset(fileSize: fileSize, maxBytes: maxBytes, tail: tail)
      if offset > 0 {
        let position = lseek(fd, off_t(offset), SEEK_SET)
        guard position >= 0 else { throw .ioFailed(code: errno) }
        guard position == off_t(offset) else { throw .ioFailed(code: -1) }
      }
      return try readChunks(fileSize: fileSize, maxBytes: maxBytes, tail: tail) {
        scratch, count throws(BoundedFileReadError) in
        while true {
          let readCount = scratch.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return unsafe WASILibc.read(fd, base, count)
          }
          if readCount >= 0 { return readCount }
          let code = errno
          if code == EINTR { continue }
          throw .ioFailed(code: code)
        }
      }
    }
  #endif
}
