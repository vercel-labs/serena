internal import SerenaHostSPI
private import Synchronization

internal protocol DesktopCoalescingPayload: Sendable {
  init()
  var isEmpty: Bool { get }
}

/// Coalescing signal channel backed by `AsyncStream<Void>` (`bufferingNewest(1)`).
/// Yields strictly outside its internal mutex so lock inversion and lost wakeups are impossible.
internal final class DesktopCoalescingChannel<Payload: DesktopCoalescingPayload>: Sendable {
  private struct State: Sendable {
    var pending = Payload()
    var hasPendingSignal: Bool = false
    var isFinished: Bool = false
  }

  private let state = Mutex(State())
  internal let signals: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  internal init() {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.signals = stream
    self.continuation = continuation
  }

  internal var hasPendingWork: Bool {
    state.withLock { !$0.isFinished && !$0.pending.isEmpty }
  }

  internal func update(_ body: (inout Payload) -> Void) {
    let shouldYield = state.withLock { current -> Bool in
      guard !current.isFinished else { return false }
      body(&current.pending)
      if current.hasPendingSignal { return false }
      current.hasPendingSignal = true
      return true
    }
    if shouldYield {
      continuation.yield(())
    }
  }

  internal func drainPending() -> Payload? {
    state.withLock { current in
      current.hasPendingSignal = false
      guard !current.pending.isEmpty else { return nil }
      var drained = Payload()
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func finish() {
    let shouldFinish = state.withLock { current -> Bool in
      guard !current.isFinished else { return false }
      current.isFinished = true
      return true
    }
    if shouldFinish {
      continuation.finish()
    }
  }
}

internal struct DesktopAppWorkBatch: DesktopCoalescingPayload {
  var events: [HostEvent] = []
  var textInputResetID: UInt64 = 0
  var dirtyObserved: Bool = false
  var a11yActionsPending: Bool = false
  var virtualScrollSyncNeeded: Bool = false
  var motionCompletionsPending: Bool = false
  var keyframeStepNeeded: Bool = false
  var windowUnpaused: Bool = false

  var isEmpty: Bool {
    events.isEmpty && !dirtyObserved && !a11yActionsPending && !virtualScrollSyncNeeded
      && !motionCompletionsPending && !keyframeStepNeeded && !windowUnpaused
  }
}

internal typealias DesktopAppWorkChannel = DesktopCoalescingChannel<DesktopAppWorkBatch>

extension DesktopAppWorkChannel {
  /// Only Thread 0 can attach the ID of the session that produced the native packets.
  /// Synthetic geometry and URL notifications leave that ID untouched when coalescing.
  internal func pushEvents(_ events: [HostEvent], textInputResetID: UInt64? = nil) {
    guard !events.isEmpty else { return }
    update { batch in
      if let textInputResetID, batch.textInputResetID != textInputResetID {
        batch.events.removeAll { $0.belongsToTextInputSession }
        batch.textInputResetID = textInputResetID
      }
      batch.events.append(contentsOf: events)
    }
  }
  internal func signalDirty() { update { $0.dirtyObserved = true } }
  internal func signalA11yActions() { update { $0.a11yActionsPending = true } }
  internal func signalVirtualScrollSync() { update { $0.virtualScrollSyncNeeded = true } }
  internal func signalMotionCompletions() { update { $0.motionCompletionsPending = true } }
  internal func signalKeyframeStep() { update { $0.keyframeStepNeeded = true } }
  internal func signalWindowUnpaused() { update { $0.windowUnpaused = true } }
}

internal struct DesktopRenderTrigger: DesktopCoalescingPayload {
  var presentRequested: Bool = false
  var liveValueChanged: Bool = false
  var pendingResize: (width: Int, height: Int)?
  var clearReconfigureRetry: Bool = false
  var pendingPresentsWithTransaction: Bool?

  var isEmpty: Bool {
    !presentRequested && !liveValueChanged && pendingResize == nil && !clearReconfigureRetry
      && pendingPresentsWithTransaction == nil
  }
}

internal typealias DesktopRenderSignalChannel = DesktopCoalescingChannel<DesktopRenderTrigger>

extension DesktopRenderSignalChannel {
  /// Park the sole consumer without draining the payload. A buffered pulse can outlive its
  /// work when a presentation burst drains the channel directly. Recheck on every pulse.
  internal func waitForWork<C: Clock<Duration>>(until deadline: C.Instant, clock: C) async -> Bool {
    func readiness() -> Bool? {
      guard !Task.isCancelled else { return false }
      let expired = clock.now >= deadline
      return state.withLock { current in
        guard !current.isFinished else { return false }
        return expired || !current.pending.isEmpty ? true : nil
      }
    }

    if let ready = readiness() { return ready }
    return await withDiscardingTaskGroup { group in
      // Only the sleeper is a child. Cancelling a child waiting on the stream would finish
      // the stream itself. The timer owns no payload and is joined before another wait.
      let failed = Atomic(false)
      group.addTask { [continuation] in
        do {
          try await clock.sleep(until: deadline, tolerance: .zero)
        } catch {
          guard !Task.isCancelled else { return }
          // A failed clock must release the waiter even when the deadline is still ahead.
          failed.store(true, ordering: .releasing)
        }
        continuation.yield()
      }
      defer { group.cancelAll() }
      for await _ in signals {
        // Failure and work can share one pulse. Sample failure first so concurrent
        // work is either visible to readiness() or leaves a fresh pulse.
        let clockFailed = failed.load(ordering: .acquiring)
        if let ready = readiness() { return ready }
        if clockFailed { return false }
      }
      return false
    }
  }

  internal func requestPresent() { update { $0.presentRequested = true } }
  internal func signalLiveValueChanged() { update { $0.liveValueChanged = true } }
  internal func setPresentsWithTransaction(_ enabled: Bool) {
    update { $0.pendingPresentsWithTransaction = enabled }
  }

  internal func requestResizeAndPresent(
    width: Int,
    height: Int,
    clearReconfigureRetry: Bool
  ) {
    update { trigger in
      trigger.pendingResize = (width, height)
      trigger.presentRequested = true
      if clearReconfigureRetry { trigger.clearReconfigureRetry = true }
    }
  }
}
