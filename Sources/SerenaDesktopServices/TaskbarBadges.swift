internal import SerenaHostSPI
private import Synchronization

/// Keep the session label independently of taskbar button lifetime. The native window thread
/// serializes these events. COM can reenter the message loop, so call out only after unlocking.
internal final class TaskbarBadges: AppBadgeDriver {
  private struct State: Sendable {
    var label: String?
    var buttons: [UInt: Bool] = [:]
    var closed = false
  }

  private let state = Mutex(State())
  private let apply: @Sendable (UInt, String?) -> Void
  private let detach: @Sendable (UInt) -> Void

  init(
    apply: @escaping @Sendable (UInt, String?) -> Void,
    detach: @escaping @Sendable (UInt) -> Void
  ) {
    self.apply = apply
    self.detach = detach
  }

  func register(_ window: UInt) -> Bool {
    state.withLock {
      guard window != 0, !$0.closed, $0.buttons[window] == nil else { return false }
      $0.buttons[window] = false
      return true
    }
  }

  func remove(_ window: UInt) {
    _ = state.withLock { $0.buttons.removeValue(forKey: window) }
  }

  func setReady(_ ready: Bool, window: UInt) {
    let label = state.withLock { current -> String? in
      guard current.buttons[window] != nil else { return nil }
      current.buttons[window] = ready
      return ready ? current.label : nil
    }
    // Explorer can issue another creation message without a preceding hide.
    if let label { apply(window, label) }
  }

  func setBadge(_ label: String?) {
    let windows = state.withLock { current -> [UInt] in
      guard !current.closed, current.label != label else { return [] }
      current.label = label
      return current.buttons.compactMap { $0.value ? $0.key : nil }
    }
    for window in windows {
      guard state.withLock({ $0.buttons[window] == true && $0.label == label }) else { continue }
      apply(window, label)
    }
  }

  func shutdown() {
    let previous = state.withLock {
      defer { $0 = State(closed: true) }
      return $0
    }
    for (window, ready) in previous.buttons {
      if ready && previous.label != nil { apply(window, nil) }
      detach(window)
    }
  }
}
