private import Synchronization

#if canImport(Dispatch)
  private import Dispatch
#endif

/// Shared admission limit for synchronous file reads and directory scans. Only admitted calls
/// reach the blocking queue. Callers waiting for capacity suspend without occupying a worker.
package final class BlockingFileIO: Sendable {
  package static let shared = BlockingFileIO(limit: 4)

  private typealias Permit = CheckedContinuation<Void, any Error>
  private struct State: Sendable {
    var available: Int
    private var entries: [(id: ObjectIdentifier, permit: Permit)?] = []
    private var head = 0

    var pendingCount: Int { entries.count - head }
    var pendingCapacity: Int { entries.capacity }

    mutating func enqueue(_ id: ObjectIdentifier, _ permit: Permit) {
      entries.append((id, permit))
    }

    mutating func popFirst() -> Permit? {
      guard head < entries.count else { return nil }
      let permit = entries[head]?.permit
      entries[head] = nil
      head += 1
      compactIfNeeded()
      return permit
    }

    mutating func remove(id: ObjectIdentifier) -> Permit? {
      guard head < entries.count,
        let index = entries[head...].firstIndex(where: { $0?.id == id })
      else { return nil }
      let permit = entries.remove(at: index)?.permit
      compactIfNeeded()
      return permit
    }

    private mutating func compactIfNeeded() {
      if head == entries.count {
        entries.removeAll(keepingCapacity: entries.capacity <= 64)
        head = 0
      } else if head >= 32 && head * 2 >= entries.count {
        entries.removeFirst(head)
        head = 0
      }
    }
  }

  #if canImport(Dispatch)
    private let queue = DispatchQueue(label: "serena.file-io", attributes: .concurrent)
  #endif
  private let state: Mutex<State>

  package init(limit: Int) {
    precondition(limit > 0)
    state = Mutex(State(available: limit))
  }

  internal var availableCount: Int { state.withLock { $0.available } }
  internal var pendingCount: Int { state.withLock { $0.pendingCount } }
  internal var pendingCapacity: Int { state.withLock { $0.pendingCapacity } }

  /// Cancellation withdraws a queued call or promptly discards a running call's result.
  /// A running syscall keeps its permit until it actually returns.
  package func run<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    #if canImport(Dispatch)
      let reply = Reply<Value>()
      // Both handlers retain the reply throughout admission, so its identity cannot be reused.
      let id = ObjectIdentifier(reply)
      return try await withTaskCancellationHandler {
        try await acquire(id)
        return try await withCheckedThrowingContinuation { continuation in
          reply.waiter.withLock { $0 = continuation }
          guard !Task.isCancelled else {
            release()
            reply.finish(.failure(CancellationError()))
            return
          }
          queue.async { [self] in
            let result: Result<Value, any Error>? =
              reply.waiter.withLock({ $0 != nil }) ? Result(catching: work) : nil
            release()
            if let result { reply.finish(result) }
          }
        }
      } onCancel: {
        cancelPending(id)
        reply.finish(.failure(CancellationError()))
      }
    #else
      // Both handlers retain the token throughout admission, so its identity cannot be reused.
      let token = WaiterToken()
      return try await withTaskCancellationHandler {
        try await acquire(ObjectIdentifier(token))
        defer { release() }
        try Task.checkCancellation()
        await Task.yield()
        try Task.checkCancellation()
        return try work()
      } onCancel: {
        cancelPending(ObjectIdentifier(token))
      }
    #endif
  }

  private func cancelPending(_ id: ObjectIdentifier) {
    let pending = state.withLock { $0.remove(id: id) }
    pending?.resume(throwing: CancellationError())
  }

  private func acquire(_ id: ObjectIdentifier) async throws {
    try await withCheckedThrowingContinuation { (permit: Permit) in
      let result: Result<Void, any Error>? = state.withLock { s in
        guard !Task.isCancelled else { return .failure(CancellationError()) }
        if s.available > 0 {
          s.available -= 1
          return .success(())
        }
        s.enqueue(id, permit)
        return nil
      }
      if let result { permit.resume(with: result) }
    }
  }

  private func release() {
    let next = state.withLock { s -> Permit? in
      if let next = s.popFirst() { return next }
      s.available += 1
      return nil
    }
    next?.resume()
  }

  #if canImport(Dispatch)
    private final class Reply<Value: Sendable>: Sendable {
      let waiter = Mutex<CheckedContinuation<Value, any Error>?>(nil)

      func finish(_ result: Result<Value, any Error>) {
        let continuation = waiter.withLock { $0.take() }
        continuation?.resume(with: result)
      }
    }
  #else
    private final class WaiterToken: Sendable {}
  #endif
}
