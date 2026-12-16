private import Synchronization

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

/// A joinable OS thread. The owner decides when to stop the body and which caller joins
/// or detaches. Only the first claim touches the immutable native handle; dropping an
/// unclaimed handle detaches it without affecting the independently retained body.
@safe
package final class NativeWorker: @unchecked Sendable {
  private let claimed = Atomic<Bool>(false)
  #if os(Windows)
    private let handle: HANDLE
  #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private let handle: pthread_t
  #endif

  private final class Entry: Sendable {
    let body: @Sendable () -> Void

    init(_ body: @escaping @Sendable () -> Void) {
      self.body = body
    }

    // Creation transfers one retain to the entry point, or releases it on failure.
    static func run(_ context: UnsafeMutableRawPointer?) {
      guard let context = unsafe context else { preconditionFailure("Missing thread entry") }
      let entry = unsafe Unmanaged<Entry>.fromOpaque(context).takeRetainedValue()
      entry.body()
    }
  }

  private static let activeWorkerThreadIDs = Mutex<Set<UInt64>>([])

  /// Returns `true` when the calling OS thread is a `NativeWorker` thread spawned by Serena.
  package static var isManagedWorkerThread: Bool {
    let tid = currentThreadID
    guard tid != 0 else { return false }
    return activeWorkerThreadIDs.withLock { $0.contains(tid) }
  }

  /// `body` can begin before this initializer returns. Publish owner state under its own lock.
  /// A zero reservation uses the platform default. Invalid sizes fail before transferring
  /// ownership of the body. The user-initiated priority hint applies on Darwin.
  package init?(
    name: String, stackReservation: Int = 0, userInitiated: Bool = false,
    body: @escaping @Sendable () -> Void
  ) {
    guard stackReservation >= 0 else { return nil }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var attributes = pthread_attr_t()
      guard unsafe pthread_attr_init(&attributes) == 0 else { return nil }
      defer { _ = unsafe pthread_attr_destroy(&attributes) }
      if stackReservation > 0 {
        guard unsafe pthread_attr_setstacksize(&attributes, stackReservation) == 0 else {
          return nil
        }
      }
      #if canImport(Darwin)
        if userInitiated {
          _ = unsafe pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0)
        }
      #endif
    #endif
    let entry = Entry {
      let tid = NativeWorker.currentThreadID
      if tid != 0 {
        NativeWorker.activeWorkerThreadIDs.withLock { _ = $0.insert(tid) }
      }
      defer {
        if tid != 0 {
          NativeWorker.activeWorkerThreadIDs.withLock { _ = $0.remove(tid) }
        }
      }
      NativeWorker.setCurrentThreadName(name)
      body()
    }
    let raw = unsafe Unmanaged.passRetained(entry).toOpaque()
    #if os(Windows)
      let created = unsafe CreateThread(
        nil, SIZE_T(stackReservation),
        { context -> DWORD in
          unsafe Entry.run(context)
          return 0
        },
        raw, stackReservation > 0 ? DWORD(STACK_SIZE_PARAM_IS_A_RESERVATION) : 0, nil
      )
      guard let created = unsafe created else {
        unsafe Unmanaged<Entry>.fromOpaque(raw).release()
        return nil
      }
      unsafe self.handle = created
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      #if canImport(Darwin) || canImport(Musl)
        var created: pthread_t?
      #else
        var created: pthread_t = 0
      #endif
      let status = unsafe pthread_create(
        &created, &attributes,
        { context in
          unsafe Entry.run(context)
          return nil
        },
        raw
      )
      guard status == 0 else {
        unsafe Unmanaged<Entry>.fromOpaque(raw).release()
        return nil
      }
      #if canImport(Darwin) || canImport(Musl)
        guard let created = unsafe created else { preconditionFailure("Missing worker handle") }
        unsafe self.handle = created
      #else
        self.handle = created
      #endif
    #else
      unsafe Unmanaged<Entry>.fromOpaque(raw).release()
      return nil
    #endif
  }

  deinit { detach() }

  /// Call only from a different thread. The owner must coordinate any secondary waiters.
  package func join() {
    guard !claimed.exchange(true, ordering: .relaxed) else { return }
    #if os(Windows)
      let status = unsafe WaitForSingleObject(handle, WinSDK.INFINITE)
      _ = unsafe CloseHandle(handle)
      precondition(status == WAIT_OBJECT_0, "Worker wait failed")
    #elseif canImport(Darwin) || canImport(Musl)
      let status = unsafe pthread_join(handle, nil)
      precondition(status == 0, "pthread_join failed: \(status)")
    #elseif canImport(Glibc) || canImport(Android)
      let status = pthread_join(handle, nil)
      precondition(status == 0, "pthread_join failed: \(status)")
    #endif
  }

  package func detach() {
    guard !claimed.exchange(true, ordering: .relaxed) else { return }
    #if os(Windows)
      _ = unsafe CloseHandle(handle)
    #elseif canImport(Darwin) || canImport(Musl)
      _ = unsafe pthread_detach(handle)
    #elseif canImport(Glibc) || canImport(Android)
      _ = pthread_detach(handle)
    #endif
  }

  /// Identifies a live native thread; OS identifiers can be reused after exit.
  package static var currentThreadID: UInt64 {
    #if os(Windows)
      return UInt64(GetCurrentThreadId())
    #elseif canImport(Darwin)
      var tid: UInt64 = 0
      unsafe pthread_threadid_np(nil, &tid)
      return tid
    #elseif canImport(Musl)
      return UInt64(UInt(bitPattern: unsafe pthread_self()))
    #elseif canImport(Android)
      return UInt64(bitPattern: Int64(pthread_self()))
    #elseif canImport(Glibc)
      return UInt64(pthread_self())
    #else
      return 0
    #endif
  }

  private static func setCurrentThreadName(_ name: String) {
    guard !name.isEmpty else { return }
    #if os(Windows)
      name.withCString(encodedAs: UTF16.self) { wide in
        _ = unsafe SetThreadDescription(GetCurrentThread(), wide)
      }
    #elseif canImport(Darwin)
      _ = truncated(name, limit: 63).withCString { unsafe pthread_setname_np($0) }
    #elseif canImport(Glibc)
      typealias SetName = @convention(c) (pthread_t, UnsafePointer<CChar>) -> Int32
      guard
        let setName = unsafe DynamicLibrary.unsafeProcessSymbol(
          named: "pthread_setname_np", as: SetName.self
        )
      else { return }
      _ = truncated(name, limit: 15).withCString { unsafe setName(pthread_self(), $0) }
    #elseif canImport(Musl) || canImport(Android)
      _ = truncated(name, limit: 15).withCString { unsafe pthread_setname_np(pthread_self(), $0) }
    #endif
  }

  private static func truncated(_ name: String, limit: Int) -> String {
    guard name.utf8.count > limit else { return name }
    var result = ""
    for scalar in name.unicodeScalars {
      if result.utf8.count + scalar.utf8.count > limit { break }
      result.unicodeScalars.append(scalar)
    }
    return result
  }
}
