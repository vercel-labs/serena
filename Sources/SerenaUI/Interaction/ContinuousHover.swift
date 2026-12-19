private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime

/// Keeps the handlers that actually entered so removal still emits an end transition.
@AppActor
internal struct ContinuousHoverState {
  private struct Listener {
    let handler: InputHandlers.Hover
    let point: SIMD2<Float>
  }

  private var active: [NodeID: [Listener]] = [:]

  mutating func update(
    point: SIMD2<Float>, hits: [PickHit], actions: [NodeID: ActionRecord],
    spaces: [CoordinateSpace: NodeID], presented: [HitEntry], stationary: Bool
  ) {
    var next: [NodeID: [Listener]] = [:]
    for hit in hits {
      guard let action = actions[hit.nodeID], !action.disabled, next[hit.nodeID] == nil,
        let handlers = action.interactionExtras?.inputHandlers.hover, !handlers.isEmpty
      else { continue }
      next[hit.nodeID] = handlers.map { handler in
        var location = point
        switch handler.space.backing {
        case .global: break
        case .local:
          location = Self.local(point, rect: hit.rect, transform: hit.transform)
        case .named:
          if let id = spaces[handler.space],
            let entry = presented.first(where: { $0.nodeID == id })
          {
            location = Self.local(point, rect: entry.rect, transform: entry.transform)
          }
        }
        return Listener(handler: handler, point: location)
      }
    }
    for (id, listeners) in active where next[id] == nil {
      for listener in listeners { listener.handler.perform(.ended) }
    }
    for (id, listeners) in next {
      for (index, listener) in listeners.enumerated() {
        if stationary, let previous = active[id], previous.indices.contains(index),
          previous[index].point == listener.point,
          previous[index].handler.space == listener.handler.space
        {
          continue
        }
        listener.handler.perform(.active(listener.point))
      }
    }
    active = next
  }

  mutating func clear() {
    for listeners in active.values {
      for listener in listeners { listener.handler.perform(.ended) }
    }
    active.removeAll(keepingCapacity: true)
  }

  mutating func prune(actions: [NodeID: ActionRecord]) {
    for (id, listeners) in active {
      guard actions[id]?.inputHandlers.hasHover != true || actions[id]?.disabled == true else {
        continue
      }
      active.removeValue(forKey: id)
      for listener in listeners { listener.handler.perform(.ended) }
    }
  }

  private static func local(
    _ point: SIMD2<Float>, rect: LayoutRect, transform: HitTransform
  ) -> SIMD2<Float> {
    (transform.inverse?.apply(to: point) ?? point) - SIMD2(rect.x, rect.y)
  }
}

extension SerenaAppHost {
  /// A pressed control may move away from a stationary pointer as its parent scrolls.
  internal var observesStationaryPointer: Bool {
    pointerArena.lastPointerPosition != nil
      && (tables.hasHoverHandlers || pointerArena.hoveredIndicatorID != nil
        || pointerArena.activePressedNodeID != nil)
  }

  /// Re-pick the committed presentation without synthesizing a pointer move or drag.
  internal func refreshStationaryHover() async {
    guard observesStationaryPointer, let point = pointerArena.lastPointerPosition
    else { return }
    let (result, presented, redraw, _) = await session.pipeline.pickPointer(
      at: point, lastPosition: point, pressed: pointerArena.primaryDown,
      includePresentation: !pointerArena.gestureHost.coordinateSpaceNodeIDs.isEmpty
    )
    guard pointerArena.lastPointerPosition == point else { return }
    let hits = effectiveHits(from: result.hits)
    if pointerArena.hoveredIndicatorID != nil {
      await pointerArena.syncIndicatorHover(
        result, at: lastTimestamp, tables: tables, session: session, subtreeCache: subtreeCache,
        markNeedsPresent: { needsPresent = true }
      )
    }
    let highlighted = pointerArena.displayedPressedNodeID(in: tables)
    if pointerArena.updateHoverState(
      for: .moved, hits: pointerArena.hoveredIndicatorID == nil ? hits : [],
      actions: tables.actionsByNodeID,
      session: session, presented: presented, stationary: true
    ) || redraw {
      needsPresent = true
    }
    pointerArena.refreshPressedPreview(
      from: highlighted, tables: tables, subtreeCache: subtreeCache)
  }
}

extension PointerArena {
  // MARK: - Hover Tracking

  fileprivate var primaryDown: Bool {
    if case .down(_, .primary, _) = state.phase { return true }
    return false
  }

  internal func pickAndUpdateHover(
    _ pointer: PointerEvent, at timestamp: Double,
    tables: CommitTableIndex, textSelection: TextSelectionCoordinator,
    session: AppSession, subtreeCache: SubtreeCacheStore, markNeedsPresent: () -> Void
  ) async -> (result: PickResult, presented: [HitEntry], activeHits: [PickHit]) {
    if pointer.phase == .exited || pointer.phase == .cancelled {
      lastPointerPosition = nil
    } else if pointer.position.x.isFinite && pointer.position.y.isFinite {
      lastPointerPosition = pointer.position
    }
    let needsPresentation =
      pointer.phase == .down || !gestureHost.coordinateSpaceNodeIDs.isEmpty
      || (pointer.phase == .moved && textSelection.editableDragState != .idle)
    // Picking precedes the pointer machine step for this event.
    let pressed: Bool =
      switch pointer.phase {
      case .down: (pointer.button ?? .primary) == .primary
      case .up: pointer.button != nil && pointer.button != .primary && primaryDown
      case .exited, .cancelled: false
      case .entered, .moved: primaryDown
      }
    let (result, presented, redraw, hasIndicators) = await session.pipeline.pickPointer(
      at: pointer.position, lastPosition: lastPointerPosition, pressed: pressed,
      includePresentation: needsPresentation
    )
    let activeHits = tables.effectiveHits(
      from: result.hits, session: session, subtreeCache: subtreeCache
    )
    if (state.phase == .idle && hasIndicators) || hoveredIndicatorID != nil {
      await syncIndicatorHover(
        result, at: timestamp, tables: tables, session: session, subtreeCache: subtreeCache,
        markNeedsPresent: markNeedsPresent
      )
    }
    let highlighted = displayedPressedNodeID(in: tables)
    if updateHoverState(
      for: pointer.phase, hits: hoveredIndicatorID == nil ? activeHits : [],
      actions: tables.actionsByNodeID, session: session,
      presented: presented
    ) || redraw {
      markNeedsPresent()
    }

    refreshPressedPreview(from: highlighted, tables: tables, subtreeCache: subtreeCache)
    return (result, presented, activeHits)
  }

  fileprivate func refreshPressedPreview(
    from highlighted: NodeID?, tables: CommitTableIndex, subtreeCache: SubtreeCacheStore
  ) {
    let next = displayedPressedNodeID(in: tables)
    if highlighted != next {
      if let highlighted { subtreeCache.markSubtreesContaining(highlighted) }
      if let next { subtreeCache.markSubtreesContaining(next) }
    }
  }

  /// Disabled controls leave the hit routes immediately. End their hover once, even if
  /// the pointer is parked until after they become enabled again.
  internal func pruneHover(keeping liveNodeIDs: Set<NodeID>, actions: [NodeID: ActionRecord]) {
    for id in hoveredNodeIDs {
      guard liveNodeIDs.contains(id), let action = actions[id], action.hasHoverCallback else {
        hoveredNodeIDs.remove(id)
        continue
      }
      if action.disabled {
        hoveredNodeIDs.remove(id)
        action.onMenuHighlight?(false)
        action.onHover?(false)
      }
    }
  }

  internal func updateHoverState(
    for phase: PointerPhase,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession,
    presented: [HitEntry] = [],
    stationary: Bool = false
  ) -> Bool {
    if phase == .exited || phase == .cancelled {
      return clearHoverState(actions: actions)
    }
    var changed = false
    if let point = lastPointerPosition {
      changed = inlineHover.update(point: point, hits: hits, actions: actions, session: session)
      continuousHover.update(
        point: point, hits: hits, actions: actions,
        spaces: gestureHost.coordinateSpaceNodeIDs, presented: presented, stationary: stationary
      )
    }
    if stationary { help.validate(hits: hits, actions: actions) }
    lastHoverHits = hits
    lastHoverHitNodeIDs = hits.map(\.nodeID)
    let nextHovered = Set(
      hits.compactMap { hit -> NodeID? in
        let id = hit.nodeID
        guard let action = actions[id], action.hasHoverCallback, !action.disabled else {
          return nil
        }
        // Opening a menu from the keyboard may put a row under a parked pointer.
        // Wait for pointer input before taking selection away from the keyboard.
        if stationary, !hoveredNodeIDs.contains(id),
          action.onMenuHighlight != nil || hit.role == SemanticRole.menuItem.jsonName
        {
          return nil
        }
        return id
      }
    )
    for exited in hoveredNodeIDs where !nextHovered.contains(exited) {
      actions[exited]?.onMenuHighlight?(false)
      actions[exited]?.onHover?(false)
    }
    for entered in nextHovered where !hoveredNodeIDs.contains(entered) {
      actions[entered]?.onMenuHighlight?(true)
      actions[entered]?.onHover?(true)
    }
    hoveredNodeIDs = nextHovered
    return changed
  }

  /// Let keys navigate from the current highlight, even if layout later moves the row
  /// away from the pointer. Real movement within the same row can then enter it again.
  internal func releaseMenuHover(actions: [NodeID: ActionRecord]) {
    guard !hoveredNodeIDs.isEmpty else { return }
    for hit in lastHoverHits {
      guard let action = actions[hit.nodeID],
        action.onMenuHighlight != nil || hit.role == SemanticRole.menuItem.jsonName,
        hoveredNodeIDs.remove(hit.nodeID) != nil
      else { continue }
      action.onHover?(false)
    }
  }

  internal func clearHoverState(actions: [NodeID: ActionRecord]) -> Bool {
    help.dismiss()
    continuousHover.clear()
    for exited in hoveredNodeIDs {
      actions[exited]?.onMenuHighlight?(false)
      actions[exited]?.onHover?(false)
    }
    hoveredNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHitNodeIDs.removeAll(keepingCapacity: true)
    lastHoverHits.removeAll(keepingCapacity: true)
    lastPointerPosition = nil
    return inlineHover.clear()
  }
}

/// Keeps the active fragment independent of the owning text node's ordinary hover state.
@AppActor
internal struct InlineHoverState {
  private struct Active {
    let nodeID: NodeID
    var link: TextLinkRange
    let hit: InlineTextHit

    @AppActor func notify(_ entered: Bool) {
      hit.hoverTarget?.set(entered ? 1 : 0)
      link.hover?.value(entered, hit.rect, hit.wasTruncated)
    }
  }

  private var active: Active?

  mutating func update(
    point: SIMD2<Float>, hits: [PickHit], actions: [NodeID: ActionRecord], session: AppSession
  ) -> Bool {
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled, !record.textLinkRanges.isEmpty,
        let fragment = session.inlineTextHit(at: point, in: hit),
        let link = record.textLinkRanges.first(where: { $0.range == fragment.range }),
        link.hasHoverPaint || link.hover != nil
      else { continue }
      let next = Active(nodeID: hit.nodeID, link: link, hit: fragment)
      if let previous = active, previous.nodeID == hit.nodeID,
        previous.link.linkID == link.linkID, previous.link.url == link.url,
        previous.hit.range == fragment.range,
        previous.hit.hoverTarget === fragment.hoverTarget
      {
        active = next
        if previous.hit.rect != fragment.rect || previous.hit.wasTruncated != fragment.wasTruncated
        {
          next.notify(true)
        }
        return false
      }
      let changed = clear()
      active = next
      next.notify(true)
      return changed || fragment.hoverTarget != nil
    }
    return clear()
  }

  @discardableResult
  mutating func clear() -> Bool {
    let previous = active
    active = nil
    previous?.notify(false)
    return previous?.hit.hoverTarget != nil
  }

  mutating func prune(actions: [NodeID: ActionRecord]) {
    guard let previous = active else { return }
    guard let action = actions[previous.nodeID], !action.disabled,
      let current = action.textLinkRanges.first(where: {
        $0.range == previous.link.range && $0.linkID == previous.link.linkID
          && $0.url == previous.link.url && ($0.hasHoverPaint || $0.hover != nil)
      })
    else {
      clear()
      return
    }
    active?.link = current
  }
}
