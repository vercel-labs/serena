private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Gesture, Drag-Drop, & Reorder Routing on PointerArena

extension PointerArena {
  internal func trackPressMovement(_ pointer: PointerEvent, tables: CommitTableIndex) {
    // Pointer capture can be passive. Buttons stay armed until release, even when the pointer
    // leaves and returns. A gesture that takes ownership explicitly suppresses the press.
    if case .armed(let id, _, .primary) = dragState,
      let role = tables.storedSemanticTree.node(for: SemanticNodeID(id.rawValue))?.role,
      role == .button || role == .menuItem || role == .switchControl
        || role == .checkbox || role == .radio
        || tables.actionsByNodeID[id]?.segmentGroupID != nil,
      tables.actionsByNodeID[id]?.multiTap == nil
    {
      return
    }
    _ = DragMachine.step(
      state: &dragState, sequence: &dragSequence, event: .pointerMove(position: pointer.position)
    )
  }

  /// The pressed origin owns the gesture. Buttons and choice controls highlight only
  /// a valid release target while the pointer travels.
  internal func displayedPressedNodeID(in tables: CommitTableIndex) -> NodeID? {
    guard let source = activePressedNodeID else { return nil }
    let role = tables.storedSemanticTree.node(for: SemanticNodeID(source.rawValue))?.role
    guard
      role == .button || role == .switchControl || role == .checkbox || role == .radio
        || tables.actionsByNodeID[source]?.segmentGroupID != nil
    else { return source }
    return releaseTarget(from: source, hits: lastHoverHits, tables: tables)
  }

  /// Disabled subtrees are excluded from action routing. Honor a focus-preserving control
  /// only when it owns the frontmost hit, never through a sibling or floating panel.
  internal static func preservesDisabledFocus(_ hits: [PickHit], tables: CommitTableIndex) -> Bool {
    guard let front = hits.first else { return false }
    let frontID = SemanticNodeID(front.nodeID.rawValue)
    if let scope = tables.floatingPointerScope,
      !tables.storedSemanticTree.isInSubtree(frontID, of: scope)
    {
      return false
    }
    for hit in hits {
      guard let record = tables.actionsByNodeID[hit.nodeID], record.disabled,
        record.preservesFocusOnPress
      else { continue }
      return tables.storedSemanticTree.isInSubtree(frontID, of: SemanticNodeID(hit.nodeID.rawValue))
    }
    return false
  }

  internal func releaseTarget(
    from source: NodeID, hits: [PickHit], tables: CommitTableIndex
  ) -> NodeID? {
    guard let group = tables.actionsByNodeID[source]?.segmentGroupID else {
      return hits.contains(where: { $0.nodeID == source }) ? source : nil
    }
    guard let origin = tables.actionsByNodeID[source],
      !origin.disabled || origin.inputHandlers.repeatsPress
    else { return nil }
    for hit in hits {
      guard let action = tables.actionsByNodeID[hit.nodeID], action.onPress != nil else { continue }
      return action.segmentGroupID == group && !action.disabled ? hit.nodeID : nil
    }
    return nil
  }

  internal func advanceGestures(at resolvedTime: Double, session: AppSession) {
    guard !gestureHost.activeRecognizers.isEmpty else { return }
    let pos = gestureHost.lastPointerPosition
    let lookup = makeSpaceOriginLookup(session: session)
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      _ = entry.recognizer.handle(
        .tick(timestamp: resolvedTime, position: pos, nodeRect: rect),
        spaceOrigin: lookup
      )
      claimHighPriorityGestureIfRecognized(entry)
    }
    gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
  }

  internal func routeContinuousGesture(
    _ input: GestureInput,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession
  ) {
    let candidates = collectGestureCandidates(from: hits, actions: actions)
    let lookup = makeSpaceOriginLookup(session: session)
    for entry in candidates {
      _ = entry.recognizer.handle(input, spaceOrigin: lookup)
    }
  }

  internal func handleGesturesPointer(
    _ pointer: PointerEvent,
    hits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex, subtreeCache: SubtreeCacheStore,
    session: AppSession
  ) {
    let actions = tables.actionsByNodeID
    let event = PointerEvent(
      position: pointer.position,
      button: pointer.button,
      phase: pointer.phase,
      clickCount: pointer.clickCount,
      modifiers: pointer.modifiers,
      timestamp: timestamp
    )
    gestureHost.lastPointerPosition = event.position
    let lookup = makeSpaceOriginLookup(session: session)

    switch event.phase {
    case .down:
      gestureHost.suppressChildPress = false
      gestureHost.activeRecognizers = collectGestureCandidates(from: hits, actions: actions)
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      handleDragDropPointerDown(event, hits: hits, actions: actions)
      handleReorderPointerDown(event, hits: hits, actions: actions)
    case .moved:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      handleDragDropPointerMoved(event, hits: hits, actions: actions)
      handleReorderPointerMoved(event)
    case .up:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
      func interactive(_ id: NodeID) -> Bool {
        tables.isEffectivelyInteractive(
          SemanticNodeID(id.rawValue), session: session, subtreeCache: subtreeCache
        )
      }
      handleDragDropPointerUp(event, hits: hits, actions: actions, interactive: interactive)
      handleReorderPointerUp(event, actions: actions, interactive: interactive)
    case .cancelled:
      for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
        let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
        _ = entry.recognizer.handle(
          .pointer(event, nodeRect: rect, hitNode: false),
          spaceOrigin: lookup
        )
      }
      gestureHost.cancelAll()
    case .entered, .exited:
      break
    }
  }

  private func dispatchPointerToActiveRecognizers(
    _ event: PointerEvent,
    hits: [PickHit],
    lookup: (CoordinateSpace) -> SIMD2<Float>,
    session: AppSession
  ) {
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      let isHit = hits.contains(where: { $0.nodeID == entry.nodeID })
      let transition = entry.recognizer.handle(
        .pointer(event, nodeRect: rect, hitNode: isHit),
        spaceOrigin: lookup
      )
      if entry.priority == .normal {
        // The release can be the first sample past a drag's minimum distance.
        switch transition {
        case .changed, .ended(is DragGesture.Value):
          gestureHost.suppressChildPress = true
        default: break
        }
      }
      claimHighPriorityGestureIfRecognized(entry)
    }
  }

  private func claimHighPriorityGestureIfRecognized(_ entry: GestureHostState.ActiveRecognizerEntry)
  {
    guard entry.priority == .high, entry.recognizer.hasRecognized,
      !gestureHost.suppressChildPress
    else { return }
    gestureHost.suppressChildPress = true
    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &sequence,
      event: .claimHighPriorityGesture(nodeID: entry.nodeID)
    )
  }

  private func collectGestureCandidates(
    from hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) -> [GestureHostState.ActiveRecognizerEntry] {
    var high: [GestureHostState.ActiveRecognizerEntry] = []
    var normal: [GestureHostState.ActiveRecognizerEntry] = []
    var simultaneous: [GestureHostState.ActiveRecognizerEntry] = []

    var blockedDescendants = false
    for hit in hits.reversed() {
      guard let record = actions[hit.nodeID], !record.disabled,
        !record.gestures.isEmpty
      else { continue }
      for (idx, attachment) in record.gestures.enumerated() {
        let includeSelf = attachment.mask.contains(.gesture) && !blockedDescendants
        if includeSelf {
          let recognizer = obtainRecognizer(for: hit.nodeID, index: idx, attachment: attachment)
          let entry = GestureHostState.ActiveRecognizerEntry(
            nodeID: hit.nodeID,
            attachmentIndex: idx,
            priority: attachment.priority,
            recognizer: recognizer
          )
          switch attachment.priority {
          case .high: high.append(entry)
          case .normal: normal.insert(entry, at: 0)
          case .simultaneous: simultaneous.append(entry)
          }
        }
        if !attachment.mask.contains(.subviews) {
          blockedDescendants = true
        }
      }
    }

    var selected: [GestureHostState.ActiveRecognizerEntry] = []
    if let topHigh = high.first {
      selected.append(topHigh)
    } else if let topNormal = normal.first {
      selected.append(topNormal)
    }
    selected.append(contentsOf: simultaneous)
    return selected
  }

  private func obtainRecognizer(
    for nodeID: NodeID,
    index: Int,
    attachment: GestureAttachment
  ) -> any AnyGestureRecognizer {
    let key = GestureHostState.PersistentRecognizerKey(nodeID: nodeID, attachmentIndex: index)
    let fresh = attachment.buildRecognizer()
    if let existing = gestureHost.persistentRecognizers[key], !existing.isTerminal {
      fresh.adoptInFlightState(from: existing)
    }
    gestureHost.persistentRecognizers[key] = fresh
    return fresh
  }

  private func makeSpaceOriginLookup(session: AppSession) -> (CoordinateSpace) -> SIMD2<Float> {
    let spaces = gestureHost.coordinateSpaceNodeIDs
    return { space in
      guard let nodeID = spaces[space], let rect = session.lastLayoutRect(for: nodeID) else {
        return .zero
      }
      return SIMD2(rect.x, rect.y)
    }
  }

}

// MARK: - Drag & Drop

extension PointerArena {

  private func handleDragDropPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled, record.draggable != nil else {
        continue
      }
      gestureHost.dragDropSession = .armed(sourceNodeID: hit.nodeID, startPos: pointer.position)
      return
    }
  }

  private func handleDragDropPointerMoved(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    switch gestureHost.dragDropSession {
    case .idle:
      return
    case .armed(let src, let startPos):
      let d = pointer.position - startPos
      guard (d.x * d.x + d.y * d.y) >= 16.0 else { return }
      guard let source = actions[src], !source.disabled, let draggable = source.draggable else {
        gestureHost.dragDropSession = .idle
        return
      }
      gestureHost.suppressChildPress = true
      let payload = draggable.produce()
      let targeted = updateDropTargets(
        payload: payload, previous: [:], hits: hits, actions: actions
      )
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targets: targeted
      )
    case .dragging(let src, let payload, let previous):
      let targeted = updateDropTargets(
        payload: payload, previous: previous, hits: hits, actions: actions
      )
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targets: targeted
      )
    }
  }

  private func handleDragDropPointerUp(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    interactive: (NodeID) -> Bool
  ) {
    let previous = gestureHost.dragDropSession
    gestureHost.dragDropSession = .idle
    guard case .dragging(let source, let payload, let targets) = previous else { return }
    for target in targets.values { target.isTargeted?(false) }
    guard actions[source]?.draggable != nil, interactive(source) else { return }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      let local = SIMD2<Float>(pointer.position.x - hit.rect.x, pointer.position.y - hit.rect.y)
      if dest.perform([payload], local) { return }
    }
  }

  private func updateDropTargets(
    payload: AnyDragPayload,
    previous: [NodeID: DropDestinationSpec],
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) -> [NodeID: DropDestinationSpec] {
    var next: [NodeID: DropDestinationSpec] = [:]
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      next[hit.nodeID] = dest
    }
    for (id, target) in previous where next[id] == nil { target.isTargeted?(false) }
    for (id, target) in next where previous[id] == nil { target.isTargeted?(true) }
    return next
  }

  // MARK: - Reorder Routing

  private func handleReorderPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let item = record.reorderItem,
        gestureHost.reorderContainersByID[item.containerID] != nil
      else { continue }
      gestureHost.reorderDragSession = .armed(
        containerID: item.containerID,
        item: item.itemID,
        startPos: pointer.position
      )
      return
    }
  }

  private func handleReorderPointerMoved(_ pointer: PointerEvent) {
    guard case .armed(let cid, let item, let start) = gestureHost.reorderDragSession,
      let container = gestureHost.reorderContainersByID[cid]
    else { return }
    let distance =
      container.axis == .horizontal
      ? pointer.position.x - start.x : pointer.position.y - start.y
    guard distance.isFinite, abs(distance) >= 4 else { return }
    gestureHost.suppressChildPress = true
    gestureHost.reorderDragSession = .dragging(containerID: cid, item: item)
  }

  private func handleReorderPointerUp(
    _ pointer: PointerEvent, actions: [NodeID: ActionRecord], interactive: (NodeID) -> Bool
  ) {
    guard (pointer.button ?? .primary) == .primary else { return }
    let previous = gestureHost.reorderDragSession
    gestureHost.reorderDragSession = .idle
    guard case .dragging(let cid, let item) = previous,
      let container = gestureHost.reorderContainersByID[cid],
      let items = gestureHost.reorderItemsByContainerID[cid],
      let source = items.firstIndex(where: { actions[$0]?.reorderItem?.itemID == item }),
      actions[items[source]]?.disabled == false, interactive(items[source])
    else { return }
    let horizontal = container.axis == .horizontal
    let target = horizontal ? pointer.position.x : pointer.position.y
    guard target.isFinite else { return }
    for (index, id) in items.enumerated() {
      guard let rect = container.visualRect(id) else { return }
      let middle = horizontal ? rect.x + rect.width * 0.5 : rect.y + rect.height * 0.5
      if container.reversed ? target > middle : target < middle {
        if index != source && index != source + 1 { container.onMove([source], index) }
        return
      }
    }
    if source + 1 != items.count { container.onMove([source], items.count) }
  }
}
