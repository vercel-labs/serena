package import NIOCore

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// Framing errors raised when a peer sends an oversized, non-UTF-8, or newline-injected frame.
package enum InspectorFramingError: Error, Sendable, Equatable {
  case lineTooLong(limit: Int)
  case invalidUTF8
  case embeddedNewline
}

/// Isolated `@safe` platform helpers verifying socket file type before unlinking Unix sockets.
@safe
package enum POSIXSocketSupport {
  package enum PathKind: Sendable, Equatable {
    case missing
    case socket
    case nonSocket
    case failed(Int32)
  }

  package static func inspectPath(_ path: String) -> PathKind {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var info = stat()
      let status = path.withCString { pointer in
        unsafe lstat(pointer, &info)
      }
      if status != 0 {
        let code = errno
        return code == ENOENT ? .missing : .failed(code)
      }
      if (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFSOCK) {
        return .socket
      }
      return .nonSocket
    #elseif os(Windows)
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      if attrs == INVALID_FILE_ATTRIBUTES {
        let code = GetLastError()
        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) {
          return .missing
        }
        return .failed(Int32(truncatingIfNeeded: code))
      }
      let isReparse = (attrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0
      let isDir = (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0
      if isReparse && !isDir {
        var findData = WIN32_FIND_DATAW()
        let rawHandle = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe FindFirstFileW(wide, &findData)
        }
        if let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE {
          _ = unsafe FindClose(handle)
          if findData.dwReserved0 == DWORD(0x8000_0023) {
            return .socket
          }
        }
      }
      return .nonSocket
    #else
      return .missing
    #endif
  }

  package static func removeStaleSocketIfSafe(
    at path: String
  ) throws(InspectorServerError) {
    switch inspectPath(path) {
    case .missing:
      return
    case .nonSocket:
      throw .unixSocketPathNotASocket(path: path)
    case .failed(let code):
      throw .unixSocketCleanupFailed(path: path, errno: code)
    case .socket:
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        let rc = path.withCString { pointer in
          unsafe unlink(pointer)
        }
        if rc != 0 {
          let code = errno
          if code != ENOENT {
            throw .unixSocketCleanupFailed(path: path, errno: code)
          }
        }
      #elseif os(Windows)
        let ok = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe DeleteFileW(wide)
        }
        if !ok {
          let code = GetLastError()
          if code != DWORD(ERROR_FILE_NOT_FOUND) {
            throw .unixSocketCleanupFailed(
              path: path,
              errno: Int32(truncatingIfNeeded: code)
            )
          }
        }
      #else
        return
      #endif
    }
  }

  package static func unlinkIfSocket(path: String) {
    guard inspectPath(path) == .socket else { return }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { pointer in
        unsafe unlink(pointer)
      }
    #elseif os(Windows)
      _ = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe DeleteFileW(wide)
      }
    #endif
  }
}

/// Scans each byte once, even if the caller compacts its buffer between reads. A single
/// trailing CR is stripped before LF or EOF; a lone CR at EOF yields one empty frame.
private struct BoundedLineScanner: Sendable {
  let maxLineBytes: Int
  private var scannedBytes = 0

  init(maxLineBytes: Int) {
    self.maxLineBytes = max(maxLineBytes, 1)
  }

  mutating func next(
    in buffer: inout ByteBuffer,
    atEOF: Bool = false
  ) throws(InspectorFramingError) -> String? {
    let view = buffer.readableBytesView
    guard !view.isEmpty else { return nil }
    let newline = view.dropFirst(scannedBytes).firstIndex(of: 0x0A)
    let raw = view[..<(newline ?? view.endIndex)]
    let line = raw.last == 0x0D ? raw.dropLast() : raw
    guard line.count <= maxLineBytes else { throw .lineTooLong(limit: maxLineBytes) }
    guard newline != nil || atEOF else {
      scannedBytes = view.count
      return nil
    }
    guard let decoded = String(validating: line, as: UTF8.self) else { throw .invalidUTF8 }
    buffer.moveReaderIndex(forwardBy: raw.count + (newline == nil ? 0 : 1))
    scannedBytes = 0
    return decoded
  }
}

/// Chunk-oriented adapter for readers that do not already provide NIO's cumulation buffer.
package struct BoundedLineFramer: Sendable {
  package static let defaultMaxLineBytes: Int = 4_194_304

  package var maxLineBytes: Int { scanner.maxLineBytes }
  private var scanner: BoundedLineScanner
  private var storage = ByteBuffer()

  package init(maxLineBytes: Int = defaultMaxLineBytes) {
    scanner = BoundedLineScanner(maxLineBytes: maxLineBytes)
  }

  package mutating func append(_ bytes: [UInt8]) throws(InspectorFramingError) -> [String] {
    storage.writeBytes(bytes)
    var lines: [String] = []
    while let line = try scanner.next(in: &storage) { lines.append(line) }
    if storage.readableBytes == 0 {
      storage.clear()
    } else if storage.readerIndex >= 4_096 && storage.readerIndex >= storage.readableBytes {
      storage.discardReadBytes()
    }
    return lines
  }

  package mutating func finish() throws(InspectorFramingError) -> String? {
    defer { self = Self(maxLineBytes: maxLineBytes) }
    return try scanner.next(in: &storage, atEOF: true)
  }
}

/// Bounded newline-delimited UTF-8 frame decoder (`\n` / `\r\n`).
package struct LineFramingDecoder: ByteToMessageDecoder {
  package typealias InboundOut = String

  private var scanner: BoundedLineScanner

  package init(maxLineBytes: Int) {
    scanner = BoundedLineScanner(maxLineBytes: maxLineBytes)
  }

  package mutating func decode(
    context: ChannelHandlerContext,
    buffer: inout ByteBuffer
  ) throws -> DecodingState {
    guard let line = try scanner.next(in: &buffer) else { return .needMoreData }
    context.fireChannelRead(wrapInboundOut(line))
    return .continue
  }

  package mutating func decodeLast(
    context: ChannelHandlerContext,
    buffer: inout ByteBuffer,
    seenEOF: Bool
  ) throws -> DecodingState {
    while let line = try scanner.next(in: &buffer, atEOF: true) {
      context.fireChannelRead(wrapInboundOut(line))
    }
    return .needMoreData
  }
}

/// Newline-delimited UTF-8 frame encoder rejecting embedded CR/LF frame injection.
package struct LineFramingEncoder: MessageToByteEncoder {
  package typealias OutboundIn = String

  package init() {}

  package func encode(data: String, out: inout ByteBuffer) throws {
    if data.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) {
      throw InspectorFramingError.embeddedNewline
    }
    out.reserveCapacity(minimumWritableBytes: data.utf8.count + 1)
    out.writeString(data)
    out.writeInteger(UInt8(0x0A))
  }
}
