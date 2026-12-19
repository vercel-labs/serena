private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime

extension RenderPipeline {
  /// Re-pick once when an overlay appears under a stationary pointer. Subsequent wheel
  /// samples in the contact stay on the same single-hop path.
  internal func applyWheel(
    _ event: ScrollEvent, target: NodeID, phase: ScrollGesturePhase,
    momentum: ScrollGestureMomentumPhase, deferUntilPresented: Bool, timestamp: Double
  ) -> (changed: Bool, revealed: PickResult?) {
    let previous = scrollBarOverlayState(for: target)?.phase
    let changed = handleScrollGesture(
      nodeID: target, delta: SIMD2(Double(event.delta.x), Double(event.delta.y)),
      phase: phase, momentumPhase: momentum, isPrecise: event.isPrecise,
      hasNativePhases: event.hasNativePhases, deferUntilPresented: deferUntilPresented,
      timestamp: timestamp
    )
    guard changed, event.delta != .zero, previous == nil || previous == .fadingOut,
      scrollBarOverlayState(for: target) != nil
    else { return (changed, nil) }
    return (true, pick(at: event.position))
  }
}

extension CommitTableIndex {
  /// An overlay paints above the scroll view's children. A disabled child can cover its
  /// entire width, so check the scroll view's eligibility independently of that child.
  internal func indicatorHits(
    _ hits: [PickHit], session: AppSession, subtreeCache: SubtreeCacheStore
  ) -> [PickHit] {
    hits.filter {
      guard let action = actionsByNodeID[$0.nodeID], action.scrollEnabled, !action.disabled
      else { return false }
      return allowsPointer(
        SemanticNodeID($0.nodeID.rawValue), session: session, subtreeCache: subtreeCache
      )
    }
  }
}

extension PointerArena {
  internal func revealIndicatorUnderPointer(
    _ pick: PickResult, at timestamp: Double, tables: CommitTableIndex,
    session: AppSession, subtreeCache: SubtreeCacheStore
  ) async {
    let hits = tables.indicatorHits(pick.hits, session: session, subtreeCache: subtreeCache)
    let hover = await session.pipeline.updateIndicatorHover(
      hits: hits, at: pick.point, timestamp: timestamp, scrolling: true, frontmost: pick.nodeID
    )
    hoveredIndicatorID = hover.target
    guard hover.target != nil else { return }
    lastPointerPosition = pick.point
    _ = updateHoverState(
      for: .moved, hits: [], actions: tables.actionsByNodeID, session: session
    )
  }

  internal func syncIndicatorHover(
    _ pick: PickResult, at timestamp: Double, tables: CommitTableIndex, session: AppSession,
    subtreeCache: SubtreeCacheStore, markNeedsPresent: () -> Void
  ) async {
    let hits = tables.indicatorHits(pick.hits, session: session, subtreeCache: subtreeCache)
    let hover = await session.pipeline.updateIndicatorHover(
      hits: hits, at: lastPointerPosition, timestamp: timestamp, frontmost: pick.nodeID
    )
    hoveredIndicatorID = hover.target
    if hover.changed { markNeedsPresent() }
  }
}

extension SerenaAppHost {
  internal func dispatchPointer(
    _ pointer: PointerEvent, at time: Double, inDesktopBatch: Bool
  ) async {
    if case .indicatorCaptured(_, let id) = pointerArena.state.phase {
      await trackIndicator(id, pointer, at: time, inDesktopBatch: inDesktopBatch)
      return
    }
    if pointer.phase == .down {
      tables.setFocusRingVisible(false, subtreeCache: subtreeCache)
      if interceptsPointerDown(pointer) { return }
    }
    let initialSelection = textSelection.readOnlySelection
    let pick = await pointerArena.pickAndUpdateHover(
      pointer, at: time, tables: tables, textSelection: textSelection, session: session,
      subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
    )
    if pointer.phase == .down, pointerArena.state.phase == .idle,
      pointerArena.hoveredIndicatorID != nil,
      (pointer.button ?? .primary) == .primary,
      let id = await session.pipeline.beginIndicatorPress(
        hits: tables.indicatorHits(pick.result.hits, session: session, subtreeCache: subtreeCache),
        at: pointer.position, timestamp: time, jump: pointer.modifiers.contains(.alt),
        deferUntilPresented: inDesktopBatch, frontmost: pick.result.nodeID
      )
    {
      pointerArena.stepMachine(
        .claimIndicator(nodeID: id), actions: tables.actionsByNodeID, session: session,
        timestamp: time
      )
      pointerArena.lastPointerPosition = nil
      _ = await session.pipeline.setPointerPosition(nil)
      pointerArena.interruptScrollForIndicator(
        at: time, tables: tables, bucket: subtreeCache.scrollHost
      )
      await pointerArena.cancelBuiltInScroll(
        at: time, tables: tables, session: session, subtreeCache: subtreeCache,
        markNeedsPresent: { needsPresent = true }
      )
      await syncIndicatorScroll(id, inDesktopBatch: inDesktopBatch)
      return
    }
    await routeOutboundDrag(pointer)
    await pointerArena.handlePointer(
      pointer, pick: pick, at: time, tables: tables, textSelection: textSelection,
      accentColor: environment.theme.palette.accent, session: session,
      subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
    )
    updateRepeatingPress(pointer, at: time)
    updateHelp(pointer, at: time)
    if textSelection.readOnlySelection != initialSelection { await reportTextSelection() }
  }

  /// Own the entire primary sequence, even across a virtual remount or an exit from the window.
  /// A disappearing scroll view must never hand an unmatched release to the content below it.
  private func trackIndicator(
    _ id: NodeID, _ pointer: PointerEvent, at time: Double, inDesktopBatch: Bool
  ) async {
    let active = tables.allowsPointer(
      SemanticNodeID(id.rawValue), session: session, subtreeCache: subtreeCache
    )
    switch pointer.phase {
    case .moved:
      guard active else {
        await cancelIndicatorInteraction(at: time, inDesktopBatch: inDesktopBatch)
        return
      }
      guard
        await session.pipeline.continueIndicatorPress(
          for: id, at: pointer.position, timestamp: time, deferUntilPresented: inDesktopBatch
        )
      else { return }
    case .cancelled, .up:
      if pointer.phase == .up, let button = pointer.button, button != .primary { return }
      let released = pointer.phase == .up
      let ended = await session.pipeline.endIndicatorPress(
        for: id, at: active && released ? pointer.position : nil, timestamp: time,
        deferUntilPresented: inDesktopBatch
      )
      pointerArena.stepMachine(
        released ? .pointerUp(button: .primary) : .cancel,
        actions: tables.actionsByNodeID, session: session, timestamp: time
      )
      pointerArena.hoveredIndicatorID = nil
      if released {
        _ = await pointerArena.pickAndUpdateHover(
          pointer, at: time, tables: tables, textSelection: textSelection, session: session,
          subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
        )
      }
      guard ended else { return }
      if active && released {
        await applyScrollSnapIfNeeded(
          for: id, phase: .ended, momentumPhase: .none, hasNativePhases: false
        )
      }
    case .entered, .exited, .down:
      return
    }
    await syncIndicatorScroll(id, inDesktopBatch: inDesktopBatch)
  }

  internal func cancelIndicatorInteraction(at time: Double, inDesktopBatch: Bool) async {
    if case .indicatorCaptured(_, let id) = pointerArena.state.phase {
      _ = await session.pipeline.endIndicatorPress(
        for: id, at: nil, timestamp: time, deferUntilPresented: inDesktopBatch
      )
    } else if pointerArena.hoveredIndicatorID != nil {
      _ = await session.pipeline.updateIndicatorHover(hits: [], at: nil, timestamp: time)
    } else {
      return
    }
    pointerArena.hoveredIndicatorID = nil
    needsPresent = true
  }

  private func syncIndicatorScroll(_ id: NodeID, inDesktopBatch: Bool) async {
    needsPresent = true
    let bucket = subtreeCache.scrollHost
    if tables.actionsByNodeID[id]?.onVirtualScroll != nil {
      // A single thumb movement can cross the entire materialized list window.
      await bucket.syncVirtualScrollNodeImmediate(nodeID: id, tables: tables, session: session)
    } else if bucket.scrollRegistrations[id]?.positionBinding != nil {
      await syncUserScrollPosition(for: id)
    }
    if !inDesktopBatch { await deliverScrollUpdates() }
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
  }
}
