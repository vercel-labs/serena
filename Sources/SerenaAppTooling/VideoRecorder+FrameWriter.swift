#if !os(Windows) && !os(WASI) && canImport(Subprocess)
  private import SerenaCore
  internal import SerenaRender
  #if canImport(System)
    internal import System
  #else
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
  #endif

  /// Unix pipe writes can raise SIGPIPE before a writer can report EPIPE. A stream socket
  /// provides the same byte stream on child stdin with per-send signal suppression. Only the
  /// native worker blocks on backpressure; neither Swift tasks nor process signal handlers do.
  @safe
  internal final class VideoFrameWriter: Sendable {
    private let descriptor: FileDescriptor

    private init(_ fd: Int32) { descriptor = FileDescriptor(rawValue: fd) }
    deinit { try? descriptor.close() }

    internal static func makePair() throws -> (FileDescriptor, VideoFrameWriter) {
      #if canImport(Glibc)
        let type = Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue)
      #elseif canImport(Darwin)
        let type = SOCK_STREAM
      #else
        let type = Int32(SOCK_STREAM | SOCK_CLOEXEC)
      #endif
      var fds: [Int32] = [-1, -1]
      guard unsafe socketpair(AF_UNIX, type, 0, &fds) == 0 else { throw Errno(rawValue: errno) }
      #if canImport(Darwin)
        guard fcntl(fds[0], F_SETFD, FD_CLOEXEC) == 0, fcntl(fds[1], F_SETFD, FD_CLOEXEC) == 0
        else {
          let failure = Errno(rawValue: errno)
          _ = close(fds[0])
          _ = close(fds[1])
          throw failure
        }
      #endif
      return (FileDescriptor(rawValue: fds[0]), VideoFrameWriter(fds[1]))
    }

    internal func write(_ frames: [RGBA8Framebuffer]) async -> String? {
      defer { finish() }
      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          guard
            let worker = NativeWorker(
              name: "serena-video",
              body: {
                continuation.resume(returning: self.sendFrames(frames))
              })
          else {
            continuation.resume(returning: "stdin write failed: unable to start worker")
            return
          }
          worker.detach()
        }
      } onCancel: {
        self.finish()
      }
    }

    // Shutdown interrupts a full socket even if another process inherited the child's stdin.
    // The descriptor stays open until both the cancellation handler and the worker release it.
    internal func finish() { _ = shutdown(descriptor.rawValue, Int32(SHUT_WR)) }

    private func sendFrames(_ frames: [RGBA8Framebuffer]) -> String? {
      for frame in frames {
        let failure: String? = frame.bytes.withUnsafeBytes { bytes in
          guard let base = bytes.baseAddress else { return nil }
          var offset = 0
          while offset < bytes.count {
            let sent = unsafe send(
              descriptor.rawValue, base.advanced(by: offset), bytes.count - offset,
              Int32(MSG_NOSIGNAL)
            )
            if sent < 0 && errno == EINTR { continue }
            guard sent > 0 else { return "stdin write failed: \(Errno(rawValue: errno))" }
            offset += sent
          }
          return nil
        }
        if let failure { return failure }
      }
      return nil
    }
  }
#endif
