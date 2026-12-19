internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Pointer & Scroll Orchestration on PointerArena

extension PointerArena {
  internal func handlePointer(
    _ pointer: PointerEvent,
    pick: (PickResult, [HitEntry], [PickHit]),
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    let (result, presented, activeHits) = pick
    switch pointer.phase {
    case .down:
      if pointer.button == .secondary,
        showInlineMenu(at: pointer.position, hits: activeHits, tables: tables, session: session)
      {
        gestureHost.cancelAll()
        beginPointerDown(
          pointer, hits: [], actions: tables.actionsByNodeID, session: session, timestamp: timestamp
        )
        markNeedsPresent()
        return
      }
      handleGesturesPointer(
        pointer, hits: activeHits, at: timestamp, tables: tables, subtreeCache: subtreeCache,
        session: session
      )
      handlePointerDownTargets(
        pointer, hits: activeHits, rawHits: result.hits, presented: presented, tables: tables,
        textSelection: textSelection, accentColor: accentColor, session: session,
        subtreeCache: subtreeCache, markNeedsPresent: markNeedsPresent
      )
      beginPointerDown(
        pointer, hits: activeHits, actions: tables.actionsByNodeID,
        session: session, timestamp: timestamp
      )
    case .moved:
      await handlePointerMoved(
        pointer, presented: presented,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        accentColor: accentColor,
        session: session,
        subtreeCache: subtreeCache,
        markNeedsPresent: markNeedsPresent
      )
    case .up:
      handlePointerUp(
        pointer,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        session: session,
        subtreeCache: subtreeCache
      )
    case .cancelled:
      handlePointerCancelled(
        pointer,
        rawHits: result.hits,
        activeHits: activeHits,
        at: timestamp,
        tables: tables,
        textSelection: textSelection,
        session: session,
        subtreeCache: subtreeCache
      )
    case .entered, .exited:
      break
    }
  }

  internal func handleWindowFocusLost(
    at resolvedTime: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    let prevPressed = activePressedNodeID
    stepMachine(
      .cancel,
      actions: tables.actionsByNodeID,
      session: session,
      timestamp: resolvedTime,
      onCancelTextSelection: { textSelection.cancelAllDrags() }
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    cancelLatchedScroll(at: resolvedTime, tables: tables)
    await cancelBuiltInScroll(
      at: resolvedTime, tables: tables, session: session, subtreeCache: subtreeCache,
      markNeedsPresent: markNeedsPresent
    )
    stepMachine(
      .pruneTapTracker(keeping: nil),
      actions: tables.actionsByNodeID,
      session: session,
      timestamp: resolvedTime
    )
    gestureHost.cancelAll()
    if lastPointerPosition != nil, await session.pipeline.setPointerPosition(nil) {
      markNeedsPresent()
    }
    if clearHoverState(actions: tables.actionsByNodeID) { markNeedsPresent() }
    tables.stepFocus(
      .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
    )
  }

  internal func handleScroll(
    _ scroll: ScrollEvent,
    at timestamp: Double,
    renderInline: Bool,
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void,
    refreshNativeSurfaces: () async -> Void
  ) async throws {
    if discardsInterruptedScroll(scroll) { return }
    if tables.hasScrollHandlers,
      await interceptScroll(
        scroll, at: timestamp, tables: tables, session: session, subtreeCache: subtreeCache,
        markNeedsPresent: markNeedsPresent
      )
    {
      return
    }
    let isZeroDeltaIgnorable =
      (scroll.phase == .changed || scroll.phase == .discrete
        || (scroll.phase == .momentum
          && (scroll.momentumPhase == .changed || scroll.momentumPhase == .none)))
      && scroll.delta.x == 0 && scroll.delta.y == 0
    if isZeroDeltaIgnorable { return }

    let isInteractive: (SemanticNodeID) -> Bool = {
      tables.isEffectivelyInteractive($0, session: session, subtreeCache: subtreeCache)
    }
    let filterHits: ([PickHit]) -> [PickHit] = {
      tables.effectiveHits(from: $0, session: session, subtreeCache: subtreeCache)
    }
    let swiped = await handleSwipeScrollIfNeeded(
      scroll, tables: tables, session: session, timestamp: timestamp,
      isInteractive: isInteractive,
      effectiveHits: filterHits,
      cancelScrollGesture: { nodeID, ts in
        await self.cancelCapturedScrollGesture(
          nodeID: nodeID, at: ts, session: session, markNeedsPresent: markNeedsPresent
        )
      }
    )
    if swiped {
      markNeedsPresent()
      return
    }
    guard
      let targetNodeID = await resolveScrollTarget(
        for: scroll,
        at: timestamp,
        scrollBucket: subtreeCache.scrollHost,
        tables: tables,
        session: session,
        isInteractive: isInteractive,
        effectiveHits: filterHits,
        markNeedsPresent: markNeedsPresent
      ),
      tables.actionsByNodeID[targetNodeID]?.scrollEnabled == true,
      tables.actionsByNodeID[targetNodeID]?.disabled == false,
      isInteractive(SemanticNodeID(targetNodeID.rawValue))
    else { return }

    let response = await session.pipeline.applyWheel(
      scroll, target: targetNodeID, phase: Self.mapScrollPhase(scroll.phase),
      momentum: Self.mapMomentumPhase(scroll.momentumPhase),
      deferUntilPresented: !renderInline, timestamp: timestamp
    )
    guard response.changed else { return }
    if let pick = response.revealed, state.phase == .idle {
      await revealIndicatorUnderPointer(
        pick, at: timestamp, tables: tables,
        session: session, subtreeCache: subtreeCache)
    }
    markNeedsPresent()
    try await finalizeScrollPostGesture(
      targetNodeID: targetNodeID,
      scroll: scroll,
      at: timestamp,
      renderInline: renderInline,
      tables: tables,
      session: session,
      subtreeCache: subtreeCache,
      markNeedsPresent: markNeedsPresent,
      refreshNativeSurfaces: refreshNativeSurfaces
    )
  }

  private func finalizeScrollPostGesture(
    targetNodeID: NodeID,
    scroll: ScrollEvent,
    at timestamp: Double,
    renderInline: Bool,
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void,
    refreshNativeSurfaces: () async -> Void
  ) async throws {
    await subtreeCache.scrollHost.applyScrollSnapIfNeeded(
      for: targetNodeID,
      phase: scroll.phase,
      momentumPhase: scroll.momentumPhase,
      hasNativePhases: scroll.hasNativePhases,
      session: session,
      markNeedsPresent: markNeedsPresent
    )

    if renderInline {
      if tables.actionsByNodeID[targetNodeID]?.onVirtualScroll != nil {
        await subtreeCache.scrollHost.syncVirtualScrollNodeImmediate(
          nodeID: targetNodeID,
          tables: tables,
          session: session
        )
      }
      _ = try await session.pipeline.renderFrame(at: timestamp, recordTrace: false)
    }

    if subtreeCache.scrollHost.scrollRegistrations[targetNodeID]?.positionBinding != nil {
      await subtreeCache.scrollHost.syncUserScrollPosition(for: targetNodeID, session: session)
    }
    await refreshNativeSurfaces()
  }

  internal func cancelCapturedScrollGesture(
    nodeID: NodeID,
    at timestamp: Double,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .cancelled, isPrecise: true, timestamp: timestamp
    )
    if changed { markNeedsPresent() }
  }

  internal func cancelActiveMomentumScroll(
    nodeID: NodeID,
    at timestamp: Double,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    let changed = await session.pipeline.handleScrollGesture(
      nodeID: nodeID, delta: .zero, phase: .momentum, momentumPhase: .cancelled,
      isPrecise: true, hasNativePhases: true, timestamp: timestamp
    )
    if changed { markNeedsPresent() }
  }
}

extension PointerArena {
  private func handlePointerMoved(
    _ pointer: PointerEvent, presented: [HitEntry],
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) async {
    let prevPressed = activePressedNodeID
    if handleSwipePointerMove(
      pointer, hits: rawHits, actions: tables.actionsByNodeID,
      session: session, textSelection: textSelection, timestamp: timestamp
    ) {
      markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
      return
    }
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, tables: tables, subtreeCache: subtreeCache,
      session: session
    )
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: false, actions: tables.actionsByNodeID, session: session
    )
    trackPressMovement(pointer, tables: tables)
    textSelection.handleEditablePointerMove(
      pointer, presented: presented,
      hits: activeHits,
      tables: tables,
      session: session,
      subtreeCache: subtreeCache
    )
    await textSelection.handleReadOnlyPointerMove(
      pointer,
      hits: activeHits,
      tables: tables,
      accentColor: accentColor,
      session: session,
      markHighlightChanged: {
        subtreeCache.tracker.markRootDirty()
        markNeedsPresent()
      }
    )
  }

  private func handlePointerDownTargets(
    _ pointer: PointerEvent,
    hits: [PickHit], rawHits: [PickHit], presented: [HitEntry],
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    accentColor: Color,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    markNeedsPresent: () -> Void
  ) {
    textSelection.editableDragState = .idle
    let tree =
      hits.isEmpty
      ? tables.storedSemanticTree
      : tables.semanticTree(session: session, subtreeCache: subtreeCache)
    let targets = Self.resolvePointerDownTargets(hits: hits, tables: tables, tree: tree)

    if targets.preservesFocus {
      textSelection.pendingInlineLink = nil
    } else if let focusTarget = targets.focus {
      tables.stepFocus(
        .focus(SemanticNodeID(focusTarget.rawValue)),
        session: session, subtreeCache: subtreeCache, textSelection: textSelection
      )
    } else if tables.focusState.activeScopeID == nil, tables.effectiveFocusedNodeID != nil,
      !hits.isEmpty || !Self.preservesDisabledFocus(rawHits, tables: tables)
    {
      tables.stepFocus(
        .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection)
    }

    let button = pointer.button ?? .primary
    let isInteractiveControl =
      targets.press.map { Self.isInteractiveControlPressTarget($0, tables: tables, tree: tree) }
      ?? false
    let markChanged: () -> Void = {
      subtreeCache.tracker.markRootDirty()
      markNeedsPresent()
    }
    if let textEditTarget = targets.textEdit, button == .primary {
      textSelection.clearReadOnlySelection(session: session, markChanged: markChanged)
      textSelection.pendingInlineLink = nil
      textSelection.handleEditablePointerDown(
        pointer, fieldNodeID: textEditTarget, hits: hits, presented: presented,
        actions: tables.actionsByNodeID, session: session,
        mutateTextEdit: { binding, nodeID, notify, body in
          TextSelectionCoordinator.mutateTextEdit(
            binding: binding, nodeID: nodeID, notifyOnChange: notify,
            tables: tables, subtreeCache: subtreeCache, mutate: body
          )
        }
      )
    } else if isInteractiveControl, button == .primary {
      textSelection.clearReadOnlySelection(session: session, markChanged: markChanged)
      textSelection.pendingInlineLink = nil
    } else if button == .primary {
      _ = textSelection.handleReadOnlyAndLinkPointerDown(
        pointer, hits: hits, actions: tables.actionsByNodeID,
        orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs,
        accentColor: accentColor, session: session, markHighlightChanged: markChanged
      )
    }
    if let pressTarget = targets.press {
      let prevPressed = activePressedNodeID
      _ = DragMachine.step(
        state: &dragState,
        sequence: &dragSequence,
        event: .pointerDown(nodeID: pressTarget, position: pointer.position, button: button)
      )
      markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    }
  }

  private static func resolvePointerDownTargets(
    hits: [PickHit],
    tables: CommitTableIndex,
    tree: SemanticTree
  ) -> (focus: NodeID?, press: NodeID?, textEdit: NodeID?, preservesFocus: Bool) {
    var focusTarget: NodeID?
    var pressTarget: NodeID?
    var textEditTarget: NodeID?
    for hit in hits {
      let semID = SemanticNodeID(hit.nodeID.rawValue)
      guard let semNode = tree.node(for: semID) else { continue }
      let exposed = tables.pointerRoutes(in: tree).allowsSemanticAction(semID)
      if exposed && focusTarget == nil && semNode.isFocusable { focusTarget = hit.nodeID }
      if let record = tables.actionsByNodeID[hit.nodeID], !record.disabled {
        if pressTarget == nil && (record.onPress != nil || record.multiTap != nil) {
          if record.preservesFocusOnPress { return (nil, hit.nodeID, nil, true) }
          pressTarget = hit.nodeID
        }
        if exposed && textEditTarget == nil && record.textEditBinding != nil {
          textEditTarget = hit.nodeID
        }
      }
      if textEditTarget != nil || (focusTarget != nil && pressTarget != nil) { break }
    }
    return (focusTarget, pressTarget, textEditTarget, false)
  }

  private func handlePointerUp(
    _ pointer: PointerEvent,
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, tables: tables, subtreeCache: subtreeCache,
      session: session
    )
    let swiped = handleSwipePointerEnd(
      pointer, hits: rawHits, tables: tables, subtreeCache: subtreeCache, session: session
    )
    finishMenuDrag(pointer, hits: activeHits, tables: tables)
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: true, actions: tables.actionsByNodeID, session: session
    )
    let button = pointer.button ?? .primary
    stepMachine(
      .pointerUp(button: button), actions: tables.actionsByNodeID,
      session: session, timestamp: timestamp
    )
    guard !swiped else { return }
    textSelection.endEditableDragIfPrimary(button)
    textSelection.handleReadOnlyAndLinkPointerUp(
      pointer, hits: activeHits, actions: tables.actionsByNodeID,
      orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs, session: session
    )
    let prevPressed = activePressedNodeID
    let effects = DragMachine.step(
      state: &dragState,
      sequence: &dragSequence,
      event: .pointerUp(position: pointer.position, button: button)
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
    var clickedMultiTapNode: NodeID?
    effects.forEachEffect { effect in
      guard !suppressChildPress,
        case .clicked(let origin, _, .primary) = effect,
        // Repeating controls activate on down, independently of gesture arbitration.
        tables.actionsByNodeID[origin]?.inputHandlers.repeatsPress != true,
        let nodeID = releaseTarget(from: origin, hits: activeHits, tables: tables),
        tables.allowsPointer(
          SemanticNodeID(nodeID.rawValue), session: session, subtreeCache: subtreeCache
        ),
        let record = tables.actionsByNodeID[nodeID],
        !record.disabled
      else { return }
      if nodeID != origin {
        tables.stepFocus(
          .focus(SemanticNodeID(nodeID.rawValue)), session: session,
          subtreeCache: subtreeCache, textSelection: textSelection)
      }
      record.onPress?()
      if let multiTap = record.multiTap {
        clickedMultiTapNode = nodeID
        stepMachine(
          .recordMultiTap(nodeID: nodeID, requiredCount: multiTap.count, timestamp: timestamp),
          actions: tables.actionsByNodeID, session: session, timestamp: timestamp
        )
      }
    }
    if button == .primary {
      stepMachine(
        .pruneTapTracker(keeping: clickedMultiTapNode),
        actions: tables.actionsByNodeID, session: session, timestamp: timestamp
      )
    }
  }

  private func handlePointerCancelled(
    _ pointer: PointerEvent,
    rawHits: [PickHit],
    activeHits: [PickHit],
    at timestamp: Double,
    tables: CommitTableIndex,
    textSelection: TextSelectionCoordinator,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    handleGesturesPointer(
      pointer, hits: activeHits, at: timestamp, tables: tables, subtreeCache: subtreeCache,
      session: session
    )
    _ = handleSwipePointerEnd(
      pointer, hits: rawHits, tables: tables, subtreeCache: subtreeCache, session: session
    )
    forwardCapturedPointer(
      pointer, hits: rawHits, releaseAfter: true, actions: tables.actionsByNodeID, session: session
    )
    let prevPressed = activePressedNodeID
    stepMachine(
      .cancel, actions: tables.actionsByNodeID, session: session, timestamp: timestamp,
      onCancelTextSelection: { textSelection.cancelAllDrags() }
    )
    markPressedSubtreeDirtyIfChanged(from: prevPressed, subtreeCache: subtreeCache)
  }

  private func markPressedSubtreeDirtyIfChanged(
    from previous: NodeID?,
    subtreeCache: SubtreeCacheStore
  ) {
    let next = activePressedNodeID
    guard previous != next else { return }
    if let previous { subtreeCache.markSubtreesContaining(previous) }
    if let next { subtreeCache.markSubtreesContaining(next) }
  }

  private static func isInteractiveControlPressTarget(
    _ nodeID: NodeID,
    tables: CommitTableIndex,
    tree: SemanticTree
  ) -> Bool {
    guard let record = tables.actionsByNodeID[nodeID], !record.disabled else { return false }
    if record.multiTap != nil { return true }
    guard record.onPress != nil else { return false }
    guard let semNode = tree.node(for: SemanticNodeID(nodeID.rawValue)) else { return false }
    return semNode.isFocusable || semNode.role == .button || semNode.role == .switchControl
      || semNode.role == .link || semNode.role == .menuItem || semNode.role == .tab
  }
}
