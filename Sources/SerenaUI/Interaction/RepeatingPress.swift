private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI

/// The first action occurs on mouse down. Tracking another arrow or leaving the control
/// changes the target of the next tick without restarting the hold delay.
internal enum RepeatingPressMachine: StateMachine {
  static let delay = 0.5
  static let interval = 0.1

  enum State: Sendable, Equatable {
    case idle
    case held(NodeID, Attempt, deadline: Double)
  }

  enum Event: Sendable {
    case start(NodeID, at: Double)
    case tick(Attempt, at: Double)
    case stop
  }

  enum Effect: Sendable {
    case activate(NodeID)
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .start(let id, let time):
      guard time.isFinite else { return .none }
      state = .held(id, sequence.next(), deadline: time + delay)
      return .one(.activate(id))
    case .tick(let token, let time):
      guard case .held(let id, token, let deadline) = state,
        time.isFinite, time + 1e-9 >= deadline
      else { return .none }
      // Keep the original cadence without bursting through missed ticks after a stall.
      let elapsed = ((time - deadline + 1e-9) / interval).rounded(.down)
      state = .held(id, token, deadline: deadline + (elapsed + 1) * interval)
      return .one(.activate(id))
    case .stop:
      state = .idle
      return .none
    }
  }
}

@AppActor
internal final class RepeatingPress {
  private var machine = StateMachineRunner<RepeatingPressMachine>(initialState: .idle)
  private var timer: Task<Void, Never>?
  private var activate: (@AppActor (NodeID) -> Bool)?

  var source: NodeID? {
    guard case .held(let source, _, _) = machine.state else { return nil }
    return source
  }

  deinit { timer?.cancel() }

  func start(
    _ id: NodeID, at time: Double, live: Bool,
    activate: @escaping @AppActor (NodeID) -> Bool
  ) {
    stop()
    self.activate = activate
    send(.start(id, at: time))
    guard live, case .held(_, let token, _) = machine.state else { return }
    // A parked window has no frame ticks. The action wakes it through observation.
    let start = ContinuousClock.now
    timer = Task { @AppActor [weak self] in
      var next = RepeatingPressMachine.delay
      while !Task.isCancelled {
        do { try await Task.sleep(until: start + .seconds(next), clock: .continuous) } catch {
          return
        }
        guard let self else { return }
        let elapsed = start.duration(to: .now).components
        let now = Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
        send(.tick(token, at: time + now))
        guard case .held(_, token, let deadline) = machine.state else { return }
        next = deadline - time
      }
    }
  }

  /// Headless sessions advance the same machine on the supplied frame clock.
  @discardableResult
  func advance(to time: Double) -> Bool {
    guard timer == nil, case .held(_, let token, let deadline) = machine.state,
      time + 1e-9 >= deadline
    else { return false }
    send(.tick(token, at: time))
    return true
  }

  func stop() {
    guard machine.state != .idle else { return }
    machine.send(.stop)
    activate = nil
    timer?.cancel()
    timer = nil
  }

  private func send(_ event: RepeatingPressMachine.Event) {
    machine.send(event).forEachEffect { effect in
      if case .activate(let source) = effect, activate?(source) != true { stop() }
    }
  }
}

extension SerenaAppHost {
  /// An arrow can become disabled at a limit while its sibling remains eligible.
  /// Losing the entire group or the original source ends the gesture permanently.
  private func canRepeat(_ source: NodeID) -> Bool {
    guard pointerArena.activePressedNodeID == source, !pointerArena.gestureHost.suppressChildPress,
      let origin = tables.actionsByNodeID[source], origin.inputHandlers.repeatsPress,
      let group = origin.segmentGroupID
    else { return false }
    return tables.allowsPointer(
      SemanticNodeID(group.rawValue), session: session, subtreeCache: subtreeCache
    )
  }

  /// A captured pointer can outlive its route even without a discrete press.
  private func reconcilePointerCapture() {
    // Pruning already handles removed and disabled owners in the ordinary window.
    guard let captured = pointerArena.state.pointerCaptureNodeID,
      tables.focusState.activeScopeID != nil || tables.floatingPointerScope != nil
    else { return }
    // The trigger owns a drag into the menu it just presented.
    if case .trigger(captured) = tables.menuDrag { return }
    if !tables.allowsPointer(
      SemanticNodeID(captured.rawValue), session: session, subtreeCache: subtreeCache)
    {
      pointerArena.cancelPointerCapture()
    }
  }

  /// A release must belong to a continuously mounted, reachable press target. Reconcile
  /// after both modal focus and floating panels have claimed their pointer scopes.
  internal func reconcilePressAfterCommit() {
    reconcilePointerCapture()
    let press = pointerArena.gestureHost.repeatingPress
    if let source = press.source {
      guard !canRepeat(source) else { return }
      press.stop()
      guard pointerArena.activePressedNodeID == source else { return }
    } else {
      guard let source = pointerArena.activePressedNodeID else { return }
      if let action = tables.actionsByNodeID[source], !action.disabled,
        action.onPress != nil || action.multiTap != nil,
        tables.allowsPointer(
          SemanticNodeID(source.rawValue), session: session, subtreeCache: subtreeCache)
      {
        return
      }
    }
    _ = DragMachine.step(
      state: &pointerArena.dragState, sequence: &pointerArena.dragSequence, event: .cancel
    )
    if let preview = subtreeCache.previousPressedNodeID, tables.cachedLiveNodeIDs.contains(preview)
    {
      subtreeCache.markSubtreesContaining(preview)
    }
  }

  internal func updateRepeatingPress(_ pointer: PointerEvent, at time: Double) {
    let gestures = pointerArena.gestureHost
    switch pointer.phase {
    case .down:
      guard (pointer.button ?? .primary) == .primary else { return }
      gestures.repeatingPress.stop()
      guard let source = pointerArena.activePressedNodeID, canRepeat(source) else { return }
      gestures.repeatingPress.start(
        source, at: time, live: onWakeNeeded != nil && !environment.isHeadlessSession
      ) { [weak self] id in
        guard let self, canRepeat(id) else { return false }
        if let target = pointerArena.displayedPressedNodeID(in: tables) {
          tables.actionsByNodeID[target]?.onPress?()
        }
        return true
      }
    case .up:
      if (pointer.button ?? .primary) == .primary { gestures.repeatingPress.stop() }
    case .cancelled:
      gestures.repeatingPress.stop()
    case .moved, .entered, .exited:
      break
    }
  }
}
