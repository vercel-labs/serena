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

/// Portable `@safe` OS mutex + condition variable leaf wrapping POSIX
/// `pthread_mutex_t`/`pthread_cond_t` (with monotonic timed waits via
/// `pthread_cond_timedwait_relative_np` on Darwin and `CLOCK_MONOTONIC` on Linux/Android) and
/// Windows `SRWLOCK`/`CONDITION_VARIABLE`.
///
/// State is transferred into the lock at initialization. All subsequent access requires the
/// mutex, with `sending` enforcing isolation across the critical section. Raw lock and wait
/// operations are available only to stateless conditions protecting external synchronization.
@safe
package final class OSConditionLock<State: ~Copyable>: @unchecked Sendable {
  private var state: State

  #if os(Windows)
    private let srwLock: UnsafeMutablePointer<SRWLOCK>
    private let cond: UnsafeMutablePointer<CONDITION_VARIABLE>
  #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    private let cond: UnsafeMutablePointer<pthread_cond_t>
  #endif

  package convenience init() where State == Void {
    self.init(())
  }

  package init(_ state: consuming sending State) {
    self.state = state
    #if os(Windows)
      let lockPtr = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
      let condPtr = UnsafeMutablePointer<CONDITION_VARIABLE>.allocate(capacity: 1)
      unsafe lockPtr.initialize(to: SRWLOCK())
      unsafe condPtr.initialize(to: CONDITION_VARIABLE())
      unsafe InitializeSRWLock(lockPtr)
      unsafe InitializeConditionVariable(condPtr)
      unsafe self.srwLock = lockPtr
      unsafe self.cond = condPtr
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let mutexPtr = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
      let condPtr = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
      unsafe mutexPtr.initialize(to: pthread_mutex_t())
      unsafe condPtr.initialize(to: pthread_cond_t())
      let mutexStatus = unsafe pthread_mutex_init(mutexPtr, nil)
      precondition(mutexStatus == 0, "pthread_mutex_init failed (errno: \(mutexStatus))")
      #if canImport(Darwin)
        let condStatus = unsafe pthread_cond_init(condPtr, nil)
      #else
        var attr = pthread_condattr_t()
        let attrStatus = unsafe pthread_condattr_init(&attr)
        precondition(attrStatus == 0, "pthread_condattr_init failed (errno: \(attrStatus))")
        let clockStatus = unsafe pthread_condattr_setclock(&attr, clockid_t(CLOCK_MONOTONIC))
        precondition(clockStatus == 0, "pthread_condattr_setclock failed (errno: \(clockStatus))")
        let condStatus = unsafe pthread_cond_init(condPtr, &attr)
        _ = unsafe pthread_condattr_destroy(&attr)
      #endif
      precondition(condStatus == 0, "pthread_cond_init failed (errno: \(condStatus))")
      unsafe self.mutex = mutexPtr
      unsafe self.cond = condPtr
    #endif
  }

  deinit {
    #if os(Windows)
      unsafe cond.deallocate()
      unsafe srwLock.deallocate()
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe pthread_cond_destroy(cond)
      _ = unsafe pthread_mutex_destroy(mutex)
      unsafe cond.deallocate()
      unsafe mutex.deallocate()
    #endif
  }

  private func acquire() {
    #if os(Windows)
      unsafe AcquireSRWLockExclusive(srwLock)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe pthread_mutex_lock(mutex)
    #endif
  }

  private func release() {
    #if os(Windows)
      unsafe ReleaseSRWLockExclusive(srwLock)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe pthread_mutex_unlock(mutex)
    #endif
  }

  /// Recheck the predicate after each wakeup. Each access ends before the OS releases the
  /// mutex. Once ready, the body sees the same state under the uninterrupted lock.
  package func withState<Result: ~Copyable>(
    waitingWhile shouldWait: (inout sending State) -> Bool = { _ in false },
    _ body: (inout sending State) -> sending Result
  ) -> sending Result {
    acquire()
    defer { release() }
    while shouldWait(&state) {
      waitForSignal()
    }
    return body(&state)
  }

  /// Transfer a value into the critical section. The body can move it into the protected
  /// state or return ownership to the caller without exposing aliases to either side.
  package func withState<Input: ~Copyable, Result: ~Copyable>(
    transferring input: consuming sending Input,
    _ body: (inout sending State, consuming sending Input) -> sending Result
  ) -> sending Result {
    acquire()
    defer { release() }
    return body(&state, input)
  }

  /// Acquires the underlying mutex exclusively.
  package func lock() where State == Void { acquire() }

  /// Releases the underlying mutex.
  package func unlock() where State == Void { release() }

  /// Executes `body` while holding the lock.
  package func withLock<T, E: Error>(_ body: () throws(E) -> T) throws(E) -> T where State == Void {
    lock()
    defer { unlock() }
    return try body()
  }

  /// Atomically releases the lock and sleeps until woken by `signal()` or `broadcast()`, then
  /// reacquires the lock before returning. Caller must hold the lock.
  package func wait() where State == Void { waitForSignal() }

  private func waitForSignal() {
    #if os(WASI)
      preconditionFailure("OSConditionLock.wait() cannot block on single-threaded WASI")
    #else
      withExtendedLifetime(self) {
        #if os(Windows)
          _ = unsafe SleepConditionVariableSRW(cond, srwLock, WinSDK.INFINITE, 0)
        #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
          _ = unsafe pthread_cond_wait(cond, mutex)
        #endif
      }
    #endif
  }

  /// Repeatedly calls `wait()` while `predicate()` remains `true`. Caller must hold the lock.
  package func wait(while predicate: () -> Bool) where State == Void {
    while predicate() {
      wait()
    }
  }

  /// Repeatedly waits up to a single monotonic deadline of `timeoutMilliseconds` while
  /// `predicate()` remains `true`.
  ///
  /// - Returns: `true` if `predicate()` became `false`, or `false` if the deadline elapsed while
  ///   `predicate()` remained `true`. Caller must hold the lock.
  @discardableResult
  package func wait(timeoutMilliseconds: Int32, while predicate: () -> Bool) -> Bool
  where State == Void {
    if !predicate() {
      return true
    }
    if timeoutMilliseconds < 0 {
      wait(while: predicate)
      return true
    }
    if timeoutMilliseconds == 0 {
      return false
    }
    return withExtendedLifetime(self) {
      #if os(Windows) || canImport(Darwin)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMilliseconds))
        while predicate() {
          let remaining = ContinuousClock.now.duration(to: deadline)
          guard remaining > .zero else { return false }
          #if os(Windows)
            let ms = max(1, Self.durationMilliseconds(remaining))
            _ = unsafe SleepConditionVariableSRW(cond, srwLock, DWORD(ms), 0)
          #else
            var rel = Self.relativeTimespec(duration: remaining)
            let rc = unsafe pthread_cond_timedwait_relative_np(cond, mutex, &rel)
            if rc == ETIMEDOUT { return !predicate() }
          #endif
        }
        return true
      #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
        var ts = Self.absoluteMonotonicDeadline(afterMilliseconds: timeoutMilliseconds)
        while predicate() {
          let rc = unsafe pthread_cond_timedwait(cond, mutex, &ts)
          if rc != 0 && rc != EINTR {
            return !predicate()
          }
        }
        return true
      #elseif os(WASI)
        return false
      #else
        return !predicate()
      #endif
    }
  }

  /// Wakes one thread waiting on this condition variable.
  package func signal() {
    #if os(Windows)
      unsafe WakeConditionVariable(cond)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe pthread_cond_signal(cond)
    #endif
  }

  /// Wakes all threads waiting on this condition variable.
  package func broadcast() {
    #if os(Windows)
      unsafe WakeAllConditionVariable(cond)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe pthread_cond_broadcast(cond)
    #endif
  }

  #if canImport(Darwin)
    private static func relativeTimespec(duration: Duration) -> timespec {
      let (sec, atto) = duration.components
      if sec < 0 || (sec == 0 && atto <= 0) {
        return timespec(tv_sec: 0, tv_nsec: 1)
      }
      let ns = max(atto / 1_000_000_000, sec == 0 ? 1 : 0)
      return timespec(tv_sec: Int(sec), tv_nsec: Int(ns))
    }
  #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func absoluteMonotonicDeadline(afterMilliseconds ms: Int32) -> timespec {
      var ts = timespec()
      _ = unsafe clock_gettime(clockid_t(CLOCK_MONOTONIC), &ts)
      let addNs = Int64(ms) * 1_000_000
      let totalNs = Int64(ts.tv_nsec) + addNs
      ts.tv_sec += Int(totalNs / 1_000_000_000)
      ts.tv_nsec = Int(totalNs % 1_000_000_000)
      return ts
    }
  #elseif os(Windows)
    private static func durationMilliseconds(_ duration: Duration) -> Int64 {
      let (sec, atto) = duration.components
      return sec * 1_000 + atto / 1_000_000_000_000_000
    }
  #endif
}
