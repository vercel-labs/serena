internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - PointerInteractionMachine (SerenaCore.StateMachine)

/// Pure, deterministic state machine governing single-pointer ownership, preemption across direct
/// pointer capture, press/drag, swipe rows, high-priority gestures, and multi-tap tracking.
internal enum PointerInteractionMachine: StateMachine {
  internal enum Phase: Sendable, Equatable {
    case idle
    case down(attempt: Attempt, button: PointerButton, position: SIMD2<Float>)
    case swipeCaptured(attempt: Attempt, owner: NodeID)
    case indicatorCaptured(attempt: Attempt, owner: NodeID)
    case highPriorityGesture(attempt: Attempt, owner: NodeID)
  }

  internal struct TapRecord: Sendable, Equatable {
    internal var count: Int
    internal var lastTimestamp: Double
  }

  internal struct State: Sendable, Equatable {
    internal var phase: Phase = .idle
    internal var activeAttempt: Attempt = Attempt(rawValue: 0)
    internal var pointerCaptureNodeID: NodeID?
    internal var swipeCandidates: [NodeID] = []
    internal var swipeOwnerNodeID: NodeID?
    internal var suppressChildPress: Bool = false
    internal var tapTrackerByNodeID: [NodeID: TapRecord] = [:]
  }

  internal enum Event: Sendable, Equatable {
    case pointerDown(
      position: SIMD2<Float>,
      button: PointerButton,
      captureNodeID: NodeID?,
      swipeCandidates: [NodeID]
    )
    case claimSwipe(nodeID: NodeID)
    case claimIndicator(nodeID: NodeID)
    case claimHighPriorityGesture(nodeID: NodeID)
    case recordMultiTap(nodeID: NodeID, requiredCount: Int, timestamp: Double)
    case pruneTapTracker(keeping: NodeID?)
    case pointerUp(button: PointerButton)
    case cancel
    case prune(
      liveNodeIDs: Set<NodeID>,
      pointerCapableIDs: Set<NodeID>,
      swipeCapableIDs: Set<NodeID>,
      multiTapCapableIDs: Set<NodeID>
    )
  }

  internal enum Effect: Sendable, Equatable {
    case cancelSwipeNodes([NodeID])
    case cancelDrag
    case clearTextSelectionDrag
    case triggerMultiTap(NodeID)
  }

  internal static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    var effects: Effects<Effect> = .none
    switch event {
    case .pointerDown(let position, let button, let captureNodeID, let swipeCandidates):
      let priorSwipe = collectSwipeNodes(state: state, excluding: nil)
      if !priorSwipe.isEmpty {
        effects.append(.cancelSwipeNodes(priorSwipe))
      }
      let attempt = sequence.next()
      state.activeAttempt = attempt
      state.phase = .down(attempt: attempt, button: button, position: position)
      state.suppressChildPress = false
      state.swipeOwnerNodeID = nil
      state.swipeCandidates = (button == .primary) ? swipeCandidates : []
      state.pointerCaptureNodeID = (button == .primary) ? captureNodeID : nil

    case .claimIndicator(let nodeID):
      state.activeAttempt = sequence.next()
      state.phase = .indicatorCaptured(attempt: state.activeAttempt, owner: nodeID)
      state.tapTrackerByNodeID.removeAll(keepingCapacity: true)
    case .claimSwipe(let nodeID):
      let attempt = sequence.next()
      state.activeAttempt = attempt
      state.phase = .swipeCaptured(attempt: attempt, owner: nodeID)
      let unowned = state.swipeCandidates.filter { $0 != nodeID }
      state.swipeCandidates.removeAll(keepingCapacity: true)
      state.swipeOwnerNodeID = nodeID
      state.pointerCaptureNodeID = nil
      if !unowned.isEmpty {
        effects.append(.cancelSwipeNodes(unowned))
      }
      effects.append(.cancelDrag)
      effects.append(.clearTextSelectionDrag)

    case .claimHighPriorityGesture(let nodeID):
      let attempt = sequence.next()
      state.activeAttempt = attempt
      state.phase = .highPriorityGesture(attempt: attempt, owner: nodeID)
      state.suppressChildPress = true

    case .recordMultiTap(let nodeID, let requiredCount, let timestamp):
      stepRecordMultiTap(
        state: &state, nodeID: nodeID, requiredCount: requiredCount,
        timestamp: timestamp, effects: &effects
      )
    case .pruneTapTracker(let keep):
      if let keep {
        state.tapTrackerByNodeID = state.tapTrackerByNodeID.filter { $0.key == keep }
      } else {
        state.tapTrackerByNodeID.removeAll(keepingCapacity: true)
      }
    case .pointerUp(let button):
      if button == .primary {
        state.pointerCaptureNodeID = nil
        state.swipeOwnerNodeID = nil
        state.swipeCandidates.removeAll(keepingCapacity: true)
        state.phase = .idle
      } else if case .down(_, let pressed, _) = state.phase, pressed == button {
        state.phase = .idle
      }
    case .cancel:
      let priorSwipe = collectSwipeNodes(state: state, excluding: nil)
      if !priorSwipe.isEmpty { effects.append(.cancelSwipeNodes(priorSwipe)) }
      state.phase = .idle
      state.pointerCaptureNodeID = nil
      state.swipeOwnerNodeID = nil
      state.swipeCandidates.removeAll(keepingCapacity: true)
      state.suppressChildPress = false
      effects.append(.cancelDrag)
      effects.append(.clearTextSelectionDrag)
    case .prune(let liveNodeIDs, let pointerCapableIDs, let swipeCapableIDs, let multiTapIDs):
      stepPrune(
        state: &state, liveNodeIDs: liveNodeIDs, pointerCapableIDs: pointerCapableIDs,
        swipeCapableIDs: swipeCapableIDs, multiTapCapableIDs: multiTapIDs
      )
    }
    return effects
  }

  private static func stepRecordMultiTap(
    state: inout State,
    nodeID: NodeID,
    requiredCount: Int,
    timestamp: Double,
    effects: inout Effects<Effect>
  ) {
    let now = timestamp.isFinite ? timestamp : 0.0
    let nextCount: Int
    if let prev = state.tapTrackerByNodeID[nodeID],
      now >= prev.lastTimestamp,
      (now - prev.lastTimestamp) <= 0.4
    {
      nextCount = prev.count + 1
    } else {
      nextCount = 1
    }
    if nextCount >= requiredCount {
      state.tapTrackerByNodeID.removeValue(forKey: nodeID)
      effects.append(.triggerMultiTap(nodeID))
    } else {
      state.tapTrackerByNodeID[nodeID] = TapRecord(count: nextCount, lastTimestamp: now)
    }
  }

  private static func stepPrune(
    state: inout State,
    liveNodeIDs: Set<NodeID>,
    pointerCapableIDs: Set<NodeID>,
    swipeCapableIDs: Set<NodeID>,
    multiTapCapableIDs: Set<NodeID>
  ) {
    if let captured = state.pointerCaptureNodeID,
      !liveNodeIDs.contains(captured) || !pointerCapableIDs.contains(captured)
    {
      state.pointerCaptureNodeID = nil
    }
    if let owner = state.swipeOwnerNodeID,
      !liveNodeIDs.contains(owner) || !swipeCapableIDs.contains(owner)
    {
      state.swipeOwnerNodeID = nil
      if case .swipeCaptured = state.phase { state.phase = .idle }
    }
    if !state.swipeCandidates.isEmpty {
      state.swipeCandidates = state.swipeCandidates.filter {
        liveNodeIDs.contains($0) && swipeCapableIDs.contains($0)
      }
    }
    if !state.tapTrackerByNodeID.isEmpty {
      state.tapTrackerByNodeID = state.tapTrackerByNodeID.filter {
        liveNodeIDs.contains($0.key) && multiTapCapableIDs.contains($0.key)
      }
    }
  }

  private static func collectSwipeNodes(state: State, excluding excluded: NodeID?) -> [NodeID] {
    var nodes: [NodeID] = []
    if let owner = state.swipeOwnerNodeID, owner != excluded {
      nodes.append(owner)
    }
    for id in state.swipeCandidates where id != excluded && id != state.swipeOwnerNodeID {
      nodes.append(id)
    }
    return nodes
  }
}

// MARK: - PointerArena Collaborator

/// `@AppActor` collaborator unifying pointer capture, press/drag tracking, swipe rows, hover
/// tracking, high-level gestures, drag-and-drop, and list reorder sessions behind
/// `PointerInteractionMachine`.
@AppActor
internal final class PointerArena {
  internal var state = PointerInteractionMachine.State()
  internal var sequence = AttemptSequence()
  internal var dragState: DragMachine.State = .idle
  internal var dragSequence = AttemptSequence()
  internal let gestureHost = GestureHostState()
  // Keep the cancellation callback while captured. The committing page may disappear
  // from the action table before the pointer is released.
  private var cancelCapture: (@AppActor () -> Void)?

  private func cancelIfCaptureLost() {
    guard state.pointerCaptureNodeID == nil, let cancelCapture else { return }
    self.cancelCapture = nil
    cancelCapture()
  }

  internal var activeScrollGesture: ScrollContact?
  internal var activeSwipeScrollNodeID: NodeID?
  internal var lastPointerPosition: SIMD2<Float>?
  internal var lastPresentedCommit: UInt64 = 0
  internal var hoveredIndicatorID: NodeID?
  internal var hoveredNodeIDs: Set<NodeID> = []
  internal var lastHoverHitNodeIDs: [NodeID] = []
  internal var lastHoverHits: [PickHit] = []
  internal var continuousHover = ContinuousHoverState()
  internal let help = HelpTooltipController()
  internal var inlineHover = InlineHoverState()
  internal var scrollLatch = ScrollLatchMachine.State()

  internal var activePressedNodeID: NodeID? {
    switch dragState {
    case .armed(let id, _, .primary), .dragging(let id, _, _, _, .primary):
      return id
    default:
      return nil
    }
  }

  internal var suppressChildPress: Bool {
    state.suppressChildPress || gestureHost.suppressChildPress
  }

  internal func stepMachine(
    _ event: PointerInteractionMachine.Event,
    actions: [NodeID: ActionRecord],
    session: AppSession,
    timestamp: Double,
    onCancelTextSelection: (() -> Void)? = nil
  ) {
    let effects = PointerInteractionMachine.step(
      state: &state,
      sequence: &sequence,
      event: event
    )
    cancelIfCaptureLost()
    effects.forEachEffect { effect in
      switch effect {
      case .cancelSwipeNodes(let nodes):
        let cancelEvent = PointerEvent(
          position: .zero, button: .primary, phase: .cancelled, timestamp: timestamp
        )
        for id in nodes {
          if let handler = actions[id]?.onSwipePointer {
            _ = handler(cancelEvent, session.lastLayoutRect(for: id) ?? .zero)
          }
        }
      case .cancelDrag:
        _ = DragMachine.step(state: &dragState, sequence: &dragSequence, event: .cancel)
      case .clearTextSelectionDrag:
        onCancelTextSelection?()
      case .triggerMultiTap(let nodeID):
        actions[nodeID]?.multiTap?.action()
      }
    }
  }

  // MARK: - Pointer Capture & Swipe Routing

  internal func beginPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession,
    timestamp: Double
  ) {
    let button = pointer.button ?? .primary
    var swipeCandidates: [NodeID] = []
    if button == .primary && pointer.position.x.isFinite {
      for hit in hits {
        guard let record = actions[hit.nodeID], !record.disabled,
          record.onSwipePointer != nil
        else { continue }
        swipeCandidates.append(hit.nodeID)
      }
    }
    var captureHit: PickHit?
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled, record.onPointer != nil else {
        continue
      }
      captureHit = hit
      break
    }

    if let previous = state.pointerCaptureNodeID, previous != captureHit?.nodeID {
      state.pointerCaptureNodeID = nil
      cancelIfCaptureLost()
    }
    stepMachine(
      .pointerDown(
        position: pointer.position,
        button: button,
        captureNodeID: captureHit?.nodeID,
        swipeCandidates: swipeCandidates
      ),
      actions: actions,
      session: session,
      timestamp: timestamp
    )

    if button == .primary && pointer.position.x.isFinite {
      for hit in hits {
        guard let record = actions[hit.nodeID], !record.disabled,
          let handler = record.onSwipePointer
        else { continue }
        _ = handler(pointer, hit.rect)
      }
    }
    if let captureHit, let onPointer = actions[captureHit.nodeID]?.onPointer {
      if button == .primary {
        let rect = captureHit.rect
        cancelCapture = {
          var cancelled = pointer
          cancelled.phase = .cancelled
          onPointer(cancelled, rect)
        }
      }
      onPointer(pointer, captureHit.rect)
    }
  }

  internal func handleSwipePointerMove(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession,
    textSelection: TextSelectionCoordinator,
    timestamp: Double
  ) -> Bool {
    if let btn = pointer.button, btn != .primary { return false }
    guard pointer.position.x.isFinite else { return false }
    if let owner = state.swipeOwnerNodeID {
      guard let record = actions[owner], !record.disabled,
        let handler = record.onSwipePointer
      else {
        state.swipeOwnerNodeID = nil
        return false
      }
      let rect =
        hits.first(where: { $0.nodeID == owner })?.rect
        ?? session.lastLayoutRect(for: owner)
        ?? .zero
      _ = handler(pointer, rect)
      return true
    }
    guard !state.swipeCandidates.isEmpty else { return false }
    for candidate in state.swipeCandidates {
      guard let record = actions[candidate], !record.disabled,
        let handler = record.onSwipePointer
      else { continue }
      let rect =
        hits.first(where: { $0.nodeID == candidate })?.rect
        ?? session.lastLayoutRect(for: candidate)
        ?? .zero
      if handler(pointer, rect) {
        stepMachine(
          .claimSwipe(nodeID: candidate),
          actions: actions,
          session: session,
          timestamp: timestamp,
          onCancelTextSelection: { textSelection.cancelAllDrags() }
        )
        gestureHost.cancelAll()
        return true
      }
    }
    return false
  }

  internal func handleSwipePointerEnd(
    _ pointer: PointerEvent,
    hits: [PickHit],
    tables: CommitTableIndex,
    subtreeCache: SubtreeCacheStore,
    session: AppSession
  ) -> Bool {
    if pointer.phase == .up, let btn = pointer.button, btn != .primary {
      return false
    }
    let owner = state.swipeOwnerNodeID
    let candidates = state.swipeCandidates
    state.swipeOwnerNodeID = nil
    state.swipeCandidates.removeAll(keepingCapacity: true)
    if let owner, let record = tables.actionsByNodeID[owner],
      let handler = record.onSwipePointer
    {
      let rect =
        hits.first(where: { $0.nodeID == owner })?.rect
        ?? session.lastLayoutRect(for: owner)
        ?? .zero
      var event = pointer
      if record.disabled
        || !tables.isEffectivelyInteractive(
          SemanticNodeID(owner.rawValue), session: session, subtreeCache: subtreeCache
        )
      {
        event.phase = .cancelled
      }
      _ = handler(event, rect)
      return true
    }
    let cancelEvent = PointerEvent(
      position: pointer.position, button: .primary, phase: .cancelled, timestamp: pointer.timestamp
    )
    for id in candidates {
      guard let record = tables.actionsByNodeID[id], !record.disabled,
        let handler = record.onSwipePointer
      else { continue }
      let rect = session.lastLayoutRect(for: id) ?? .zero
      _ = handler(cancelEvent, rect)
    }
    return false
  }

  internal func forwardCapturedPointer(
    _ pointer: PointerEvent,
    hits: [PickHit],
    releaseAfter: Bool,
    actions: [NodeID: ActionRecord],
    session: AppSession
  ) {
    if pointer.phase == .up, let button = pointer.button, button != .primary { return }
    guard let captured = state.pointerCaptureNodeID else { return }
    guard let record = actions[captured], !record.disabled, let onPointer = record.onPointer
    else {
      state.pointerCaptureNodeID = nil
      cancelIfCaptureLost()
      return
    }
    if releaseAfter {
      state.pointerCaptureNodeID = nil
      cancelCapture = nil
    }
    let rect =
      hits.first(where: { $0.nodeID == captured })?.rect
      ?? session.lastLayoutRect(for: captured)
      ?? .zero
    onPointer(pointer, rect)
  }

  internal func prune(
    keeping liveNodeIDs: Set<NodeID>,
    actions: [NodeID: ActionRecord]
  ) {
    continuousHover.prune(actions: actions)
    inlineHover.prune(actions: actions)
    help.prune(actions: actions)
    if let owner = scrollLatch.owner,
      !liveNodeIDs.contains(owner.id)
        || actions[owner.id]?.inputHandlers.scroll.indices.contains(owner.index) != true
        || actions[owner.id]?.disabled == true
    {
      _ = ScrollLatchMachine.step(state: &scrollLatch, event: .reset)
    }
    hoveredNodeIDs = hoveredNodeIDs.filter { id in
      liveNodeIDs.contains(id) && actions[id]?.hasHoverCallback == true
        && actions[id]?.disabled != true
    }
    lastHoverHitNodeIDs = lastHoverHitNodeIDs.filter { liveNodeIDs.contains($0) }
    if let captured = activeScrollGesture?.primary,
      !liveNodeIDs.contains(captured) || actions[captured]?.scrollEnabled != true
        || actions[captured]?.disabled == true
    {
      activeScrollGesture = nil
    }
    if let captured = activeSwipeScrollNodeID,
      !liveNodeIDs.contains(captured) || actions[captured]?.onScrollSwipe == nil
        || actions[captured]?.disabled == true
    {
      activeSwipeScrollNodeID = nil
    }
    gestureHost.prune(keeping: liveNodeIDs, actions: actions)
    guard
      state.pointerCaptureNodeID != nil || state.swipeOwnerNodeID != nil
        || !state.swipeCandidates.isEmpty || !state.tapTrackerByNodeID.isEmpty
    else { return }

    // Only tracked IDs can be pruned. A commit need not scan every action for capabilities.
    var pointerCapable: Set<NodeID> = []
    if let id = state.pointerCaptureNodeID, let record = actions[id], !record.disabled,
      record.onPointer != nil
    {
      pointerCapable.insert(id)
    }
    var swipeCapable: Set<NodeID> = []
    func includeSwipe(_ id: NodeID) {
      if let record = actions[id], !record.disabled, record.onSwipePointer != nil {
        swipeCapable.insert(id)
      }
    }
    if let owner = state.swipeOwnerNodeID { includeSwipe(owner) }
    for id in state.swipeCandidates { includeSwipe(id) }
    let multiTapCapable = Set(
      state.tapTrackerByNodeID.keys.filter {
        guard let record = actions[$0] else { return false }
        return !record.disabled && record.multiTap != nil
      })
    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &sequence,
      event: .prune(
        liveNodeIDs: liveNodeIDs,
        pointerCapableIDs: pointerCapable,
        swipeCapableIDs: swipeCapable,
        multiTapCapableIDs: multiTapCapable
      )
    )
    cancelIfCaptureLost()
  }
}
