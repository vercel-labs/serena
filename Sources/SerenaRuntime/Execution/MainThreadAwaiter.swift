private import SerenaCore

#if !os(WASI)
  private import Synchronization
#endif

#if canImport(Darwin)
  private import Darwin
#elseif os(Linux)
  #if canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif
#endif

/// One-shot latch for synchronous headless scene discovery only. Its operation cannot
/// depend on the calling thread, the main actor or an active native event source.
@safe
package enum MainThreadAwaiter {
  #if os(Linux) && canImport(Glibc)
    private typealias GetTIDFn = @convention(c) () -> Int32
    private static let glibcGetTID: GetTIDFn? = unsafe DynamicLibrary.unsafeProcessSymbol(
      named: "gettid", as: GetTIDFn.self
    )
  #endif

  /// Whether the calling OS thread is the physical initial process thread on platforms with a
  /// direct kernel/libc check (Darwin `pthread_main_np`, Linux `gettid == getpid`). Rejects
  /// Serena `NativeWorker` threads on all platforms; Windows initial-thread identity is further
  /// validated by `SerenaMainLoop`.
  package static var isPhysicalInitialThread: Bool {
    if NativeWorker.isManagedWorkerThread { return false }
    #if canImport(Darwin)
      return pthread_main_np() == 1
    #elseif os(Linux)
      #if canImport(Glibc)
        guard let gettidFn = glibcGetTID else { return false }
        return gettidFn() == Int32(getpid())
      #elseif canImport(Musl)
        return Int32(gettid()) == Int32(getpid())
      #else
        return false
      #endif
    #else
      return true
    #endif
  }

  /// A synchronous wrapper can hide a Swift task from `noasync`. Never block a task's executor
  /// at a public launch boundary. Native windows also require the physical process initial thread.
  package static func canBlockForLaunch(nativeWindow: Bool) -> Bool {
    #if os(WASI)
      return false
    #else
      if nativeWindow && !isPhysicalInitialThread { return false }
      // Only test for presence. No task handle escapes the scoped borrow.
      return unsafe withUnsafeCurrentTask { unsafe $0 == nil }
    #endif
  }

  /// Runs `operation` on a detached background task and blocks the calling OS thread until it
  /// completes, returning its result without scheduling work on `@MainActor`.
  @available(*, noasync)
  package static func wait<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
    #if os(WASI)
      preconditionFailure("MainThreadAwaiter.wait cannot block on single-threaded WASI")
    #else
      let condition = OSConditionLock()
      let result = Mutex<T?>(nil)
      // The calling thread blocks, so the operation must not inherit its executor.
      Task.detached(priority: .userInitiated) {
        let value = await operation()
        condition.withLock {
          result.withLock { $0 = .some(value) }
          condition.signal()
        }
      }
      return condition.withLock {
        while true {
          if let value = result.withLock({ $0 }) { return value }
          condition.wait()
        }
      }
    #endif
  }

  /// Runs a throwing `operation` on a detached background task and blocks the calling OS thread
  /// until it completes, returning its value or rethrowing its error without touching `@MainActor`.
  @available(*, noasync)
  package static func waitThrowing<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) throws -> T {
    let result: Result<T, any Error> = wait {
      do {
        return .success(try await operation())
      } catch {
        return .failure(error)
      }
    }
    return try result.get()
  }
}
