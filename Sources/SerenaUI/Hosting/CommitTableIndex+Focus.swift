internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaRuntime

// MARK: - Focus, Modal Scope, Offscreen Remount, & Semantic Actions on CommitTableIndex

extension CommitTableIndex {
  internal func isWithinActiveModalScope(
    _ semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    guard let activeScope = focusState.activeScopeID else { return true }
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return tree.isInSubtree(
      semanticID, of: activeScope, skipHiddenSubtrees: true, skipDisabledSubtrees: true
    )
  }

  internal func isEffectivelyInteractive(
    _ semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return pointerRoutes(in: tree).allowsSemanticAction(semanticID)
  }

  internal func effectiveHits(
    from hits: [PickHit],
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> [PickHit] {
    guard !hits.isEmpty else { return [] }
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    return pointerRoutes(in: tree).filter(hits, tree: tree)
  }

  /// Focus can stay on the same control when switching between pointer and keyboard.
  internal func setFocusRingVisible(_ visible: Bool, subtreeCache: SubtreeCacheStore) {
    guard showsFocusRing != visible else { return }
    showsFocusRing = visible
    if let focused = effectiveFocusedNodeID {
      subtreeCache.markSubtreesContaining(NodeID(focused.rawValue))
    }
  }

  internal func stepFocus(
    _ event: FocusEvent,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator
  ) {
    let priorFocus = focusState.focusedNodeID
    let priorScope = focusState.activeScopeID
    let outgoingEdit = textEditBinding(for: priorFocus)
    if semanticTreeNeedsRebuild {
      materializeSemanticTree(session: session, subtreeCache: subtreeCache)
    }
    _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: event)
    if focusState.focusedNodeID != priorFocus || focusState.activeScopeID != priorScope
      || offscreenFocus?.nodeID != focusState.focusedNodeID
    {
      offscreenFocus = nil
    }
    storedSemanticTree.focusedID = focusState.focusedNodeID
    if focusState.focusedNodeID != priorFocus {
      syncFocusStoresFromHostFocus()
      textSelection.clearEditableDragIfFocusLost(focusedNodeID: focusState.focusedNodeID)
      if let priorFocus, let outgoingEdit {
        // Fence native events immediately, before routing the next event in the same batch.
        textSelection.inputSessionID = TextEdit.nextInputSessionID()
        TextSelectionCoordinator.mutateTextEdit(
          binding: outgoingEdit, nodeID: NodeID(priorFocus.rawValue), notifyOnChange: false,
          tables: self, subtreeCache: subtreeCache
        ) { edit in
          edit.cancelComposition()
        }
      }
      subtreeCache.tracker.markRootDirty()
    }
  }

  internal func textEditBinding(for semanticID: SemanticNodeID?) -> TextEditBinding? {
    guard let semanticID else { return nil }
    if offscreenFocus?.nodeID == semanticID { return offscreenFocus?.action?.textEditBinding }
    return actionsByNodeID[NodeID(semanticID.rawValue)]?.textEditBinding
  }

  private func cancelOutgoingComposition(
    _ binding: TextEditBinding, nodeID: NodeID, subtreeCache: SubtreeCacheStore
  ) {
    guard binding.controller.edit.isComposing else { return }
    // The rebuilt tables may lack the field's secure flag or refer to a different control.
    // Restore the outgoing edit without publishing its text into the incoming semantic tree.
    binding.controller.edit.cancelComposition()
    subtreeCache.markSubtreesContaining(nodeID)
  }

  internal func dispatchInteractiveSemanticAction(
    _ action: SemanticAction,
    nodeID: NodeID,
    semanticID: SemanticNodeID,
    value: String?,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator,
    notifyWake: () -> Void
  ) -> Bool {
    switch action {
    case .press, .select:
      return dispatchPressOrSelectAction(
        nodeID: nodeID, semanticID: semanticID, preferSelect: action == .select,
        notifyWake: notifyWake
      )
    case .focus:
      stepFocus(
        .focus(semanticID),
        session: session,
        subtreeCache: subtreeCache,
        textSelection: textSelection
      )
      let focused = focusState.focusedNodeID == semanticID
      if focused {
        setFocusRingVisible(true, subtreeCache: subtreeCache)
        notifyWake()
      }
      return focused
    case .setValue:
      let tree = semanticTree(session: session, subtreeCache: subtreeCache)
      guard tree.node(for: semanticID)?.states.contains(.readOnly) != true,
        let value,
        let binding = actionsByNodeID[nodeID]?.textEditBinding
      else { return false }
      TextSelectionCoordinator.mutateTextEdit(
        binding: binding,
        nodeID: nodeID,
        notifyOnChange: true,
        tables: self,
        subtreeCache: subtreeCache
      ) { edit in
        edit.apply(.selectAll, timestamp: nil)
        edit.apply(.insertText(value), timestamp: nil)
      }
      notifyWake()
      return true
    case .increment:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onIncrement = record.onIncrement
      else { return false }
      onIncrement()
      notifyWake()
      return true
    case .decrement:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onDecrement = record.onDecrement
      else { return false }
      onDecrement()
      notifyWake()
      return true
    case .showContextMenu:
      guard let record = actionsByNodeID[nodeID], !record.disabled,
        let onContextMenu = record.onContextMenu
      else { return false }
      onContextMenu()
      notifyWake()
      return true
    default:
      return false
    }
  }

  private func dispatchPressOrSelectAction(
    nodeID: NodeID,
    semanticID: SemanticNodeID,
    preferSelect: Bool,
    notifyWake: () -> Void
  ) -> Bool {
    let record = actionsByNodeID[nodeID].flatMap { $0.disabled ? nil : $0 }
    let handler: (@AppActor () -> Void)? =
      if preferSelect, let onSelect = record?.onSelect {
        onSelect
      } else if let inlineAction = inlineLinkActionsBySemanticID[semanticID] {
        inlineAction
      } else {
        record?.primaryActivationHandler
      }
    guard let handler else { return false }
    handler()
    notifyWake()
    return true
  }
}

// MARK: - Focus and Offscreen Scroll-Remount Reconciliation

extension CommitTableIndex {
  internal func capturePreCommitFocusSnapshot(
    hadScrollDirty: Bool,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> PreCommitFocusSnapshot? {
    if let existing = offscreenFocus, focusState.focusedNodeID == existing.nodeID {
      return PreCommitFocusSnapshot(
        nodeID: existing.nodeID, virtualScrollContainerID: existing.virtualScrollContainerID,
        rowNodeID: existing.rowNodeID, rowIdentity: existing.rowIdentity,
        isReadOnly: existing.isReadOnly, focusTarget: existing.focusTarget, action: existing.action,
        statePath: existing.statePath, focusRegistrations: existing.focusRegistrations
      )
    }
    guard hadScrollDirty, focusState.activeScopeID == nil, let focused = focusState.focusedNodeID,
      isEffectivelyInteractive(focused, session: session, subtreeCache: subtreeCache),
      let owner = owningVirtualScrollContainer(
        for: focused, session: session, subtreeCache: subtreeCache
      )
    else { return nil }
    let rawID = NodeID(focused.rawValue)
    let action = actionsByNodeID[rawID]
    guard action?.disabled != true else { return nil }
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    let rowIdentity =
      subtreeCache.scrollHost.virtualListIdentities[owner.containerID]?.mountedRowsByNodeID[
        NodeID(owner.rowNodeID.rawValue)
      ]
    return PreCommitFocusSnapshot(
      nodeID: focused, virtualScrollContainerID: owner.containerID, rowNodeID: owner.rowNodeID,
      rowIdentity: rowIdentity,
      isReadOnly: tree.node(for: focused)?.states.contains(.readOnly) == true,
      focusTarget: focusState.focus, action: action,
      statePath: subtreeCache.textFieldStatePathsByNodeID[rawID],
      focusRegistrations: focusRegistrationsByNodeID[rawID] ?? []
    )
  }

  internal func resolveProtectedNodeIDForCommit(
    preCommitFocus: PreCommitFocusSnapshot?,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) -> NodeID? {
    guard let preCommitFocus else { return nil }
    if isVirtualScrollContainerLive(
      preCommitFocus.virtualScrollContainerID, liveNodeIDs: liveNodeIDs
    ) {
      return NodeID(preCommitFocus.nodeID.rawValue)
    }
    pruneOffscreenFocusResources(
      snapshot: preCommitFocus,
      liveNodeIDs: liveNodeIDs,
      protectedPathWasVisited: protectedPathWasVisited,
      subtreeCache: subtreeCache
    )
    return nil
  }

  internal func reconcileSemanticAndFocusAfterCommit(
    tableSummary: CommitTableSummary,
    loweredFocus: SemanticNodeID?,
    loweredPressed: NodeID?,
    liveNodeIDs: Set<NodeID>,
    preCommitFocus: PreCommitFocusSnapshot?,
    outgoingEdit: TextEditBinding?,
    protectedPathWasVisited: Bool,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    textSelection: TextSelectionCoordinator
  ) {
    let needsEagerFocusReconcile =
      tableSummary.hasFocusableOrModal
      || !orderedFocusRegistrations.isEmpty
      || !previousFocusStoresByID.isEmpty
      || focusState.focusedNodeID != nil
      || offscreenFocus != nil
      || !focusState.modalStack.isEmpty
      || !focusState.dismissedModalScopes.isEmpty
    if needsEagerFocusReconcile {
      let builtTree = buildSemanticTree(
        from: tableSummary.semanticSnapshot,
        session: session,
        subtreeCache: subtreeCache,
        focusedNodeID: focusState.focusedNodeID
      )
      // Return from a dismissed popover before normal removal fallback chooses a sibling.
      // Pending programmatic focus writes are still applied after the new tree is installed.
      if let target = popoverFocusTarget, let scope = floatingPointerScope,
        let focused = focusState.focusedNodeID,
        builtTree.node(for: scope) == nil, builtTree.node(for: focused) == nil,
        builtTree.node(for: target)?.isFocusable == true, builtTree.isInteractive(target),
        focusState.tree?.isInSubtree(focused, of: scope) == true
      {
        _ = FocusStateMachine.step(
          state: &focusState, sequence: &focusSequence, event: .focus(target))
      }
      _ = FocusStateMachine.step(
        state: &focusState, sequence: &focusSequence, event: .treeUpdated(builtTree)
      )
      let preservedOffscreen = preserveOffscreenFocusAfterCommit(
        snapshot: preCommitFocus, builtTree: builtTree, liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
      )
      reconcileFocusBindingsAfterCommit(
        preservedStoreIDs: preservedOffscreen ? (offscreenFocus?.storeIDs ?? []) : [],
        subtreeCache: subtreeCache
      )
      if let preCommitFocus, offscreenFocus == nil,
        builtTree.node(for: preCommitFocus.nodeID) == nil
      {
        pruneOffscreenFocusResources(
          snapshot: preCommitFocus, liveNodeIDs: liveNodeIDs,
          protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
        )
      }
      var syncedTree = builtTree
      syncedTree.focusedID = focusState.focusedNodeID
      storedSemanticTree = syncedTree
      pendingSemanticSnapshot = nil
      semanticTreeNeedsRebuild = false
    } else {
      offscreenFocus = nil
      focusState.tree = nil
      pendingSemanticSnapshot = tableSummary.semanticSnapshot
      semanticTreeNeedsRebuild = true
    }
    subtreeCache.previousFocusedNodeID = loweredFocus
    subtreeCache.previousPressedNodeID = loweredPressed
    let focusChanged = focusState.focusedNodeID != loweredFocus
    if focusChanged {
      textSelection.clearEditableDragIfFocusLost(focusedNodeID: focusState.focusedNodeID)
      subtreeCache.tracker.markRootDirty()
    }
    // A stable field ID can switch documents. Offscreen focus still owns its saved controller.
    if let loweredFocus, let outgoingEdit,
      focusChanged || textEditBinding(for: loweredFocus)?.controller !== outgoingEdit.controller
    {
      textSelection.inputSessionID = TextEdit.nextInputSessionID()
      cancelOutgoingComposition(
        outgoingEdit, nodeID: NodeID(loweredFocus.rawValue), subtreeCache: subtreeCache
      )
    }
  }

  private func owningVirtualScrollContainer(
    for semanticID: SemanticNodeID,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> (containerID: NodeID, rowNodeID: SemanticNodeID)? {
    let tree = semanticTree(session: session, subtreeCache: subtreeCache)
    var child = semanticID
    var row: SemanticNodeID?
    var cursor = tree.parent(of: semanticID)
    var steps = 0
    let limit = max(tree.nodes.count, 1)
    while let ancestor = cursor, steps < limit {
      let ancestorNodeID = NodeID(ancestor.rawValue)
      if tree.node(for: child)?.setIndex != nil { row = child }
      if actionsByNodeID[ancestorNodeID]?.onVirtualScroll != nil {
        return (containerID: ancestorNodeID, rowNodeID: row ?? child)
      }
      child = ancestor
      cursor = tree.parent(of: ancestor)
      steps += 1
    }
    return nil
  }

  private func isVirtualScrollContainerLive(
    _ containerID: NodeID, liveNodeIDs: Set<NodeID>
  ) -> Bool {
    guard liveNodeIDs.contains(containerID), let record = actionsByNodeID[containerID] else {
      return false
    }
    return !record.disabled && record.onVirtualScroll != nil
  }

  private func pruneOffscreenFocusResources(
    snapshot: PreCommitFocusSnapshot,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) {
    if let statePath = snapshot.statePath, !protectedPathWasVisited {
      subtreeCache.viewStateStore.removePath(statePath)
    }
    let rawID = NodeID(snapshot.nodeID.rawValue)
    if !liveNodeIDs.contains(rawID) {
      subtreeCache.textFieldStatePathsByNodeID.removeValue(forKey: rawID)
    }
  }

  private func preserveOffscreenFocusAfterCommit(
    snapshot: PreCommitFocusSnapshot?,
    builtTree: SemanticTree,
    liveNodeIDs: Set<NodeID>,
    protectedPathWasVisited: Bool,
    subtreeCache: SubtreeCacheStore
  ) -> Bool {
    let wasOffscreen = offscreenFocus != nil
    guard let snapshot else {
      offscreenFocus = nil
      return false
    }
    let containerID = SemanticNodeID(snapshot.virtualScrollContainerID.rawValue)
    let containerInteractive =
      isVirtualScrollContainerLive(snapshot.virtualScrollContainerID, liveNodeIDs: liveNodeIDs)
      && builtTree.isInteractive(containerID)
    if !containerInteractive || !snapshot.hasValidRowIdentity(in: subtreeCache.scrollHost) {
      offscreenFocus = nil
      if focusState.activeScopeID == nil
        && (wasOffscreen || focusState.focusedNodeID == snapshot.nodeID)
      {
        focusState.focus = .unfocused
      }
      pruneOffscreenFocusResources(
        snapshot: snapshot, liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
      )
      return false
    }
    if builtTree.node(for: snapshot.nodeID) != nil {
      offscreenFocus = nil
      return false
    }
    guard focusState.activeScopeID == nil,
      !snapshot.isRowRemoved(in: builtTree, scrollHost: subtreeCache.scrollHost)
    else {
      offscreenFocus = nil
      if wasOffscreen && focusState.activeScopeID == nil { focusState.focus = .unfocused }
      pruneOffscreenFocusResources(
        snapshot: snapshot, liveNodeIDs: liveNodeIDs,
        protectedPathWasVisited: protectedPathWasVisited, subtreeCache: subtreeCache
      )
      return false
    }
    focusState.focus = snapshot.focusTarget
    offscreenFocus = OffscreenFocusRecord(
      nodeID: snapshot.nodeID, virtualScrollContainerID: snapshot.virtualScrollContainerID,
      rowNodeID: snapshot.rowNodeID, rowIdentity: snapshot.rowIdentity,
      isReadOnly: snapshot.isReadOnly, focusTarget: snapshot.focusTarget,
      statePath: snapshot.statePath, action: snapshot.action,
      focusRegistrations: snapshot.focusRegistrations
    )
    return true
  }

  private func reconcileFocusBindingsAfterCommit(
    preservedStoreIDs: Set<ObjectIdentifier>,
    subtreeCache: SubtreeCacheStore
  ) {
    var liveStoresByID: [ObjectIdentifier: any AnyFocusBindingStore] = [:]
    var processedPending: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let store = entry.registration.store
      let storeID = entry.registration.storeID
      liveStoresByID[storeID] = store
      store.attachDirtyTracker(subtreeCache.tracker)
      guard store.hasPendingProgrammaticWrite, processedPending.insert(storeID).inserted else {
        continue
      }
      applyPendingProgrammaticFocus(for: storeID)
      store.markProgrammaticWriteSynced()
    }
    if let existing = offscreenFocus, focusState.focusedNodeID == existing.nodeID {
      for reg in existing.focusRegistrations where reg.store.hasPendingProgrammaticWrite {
        guard processedPending.insert(reg.storeID).inserted else { continue }
        if !reg.matchesCurrentProgrammaticValue() {
          _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: .blur)
        }
        reg.store.markProgrammaticWriteSynced()
      }
    }
    if let existingOffscreen = offscreenFocus,
      focusState.focusedNodeID != existingOffscreen.nodeID
    {
      offscreenFocus = nil
    }
    let effectivePreserved: Set<ObjectIdentifier> = offscreenFocus != nil ? preservedStoreIDs : []
    syncFocusStoresFromHostFocus(preservedStoreIDs: effectivePreserved)

    for (priorID, priorStore) in previousFocusStoresByID where liveStoresByID[priorID] == nil {
      if effectivePreserved.contains(priorID) {
        liveStoresByID[priorID] = priorStore
        continue
      }
      priorStore.syncUnfocusedFromHost()
      priorStore.markProgrammaticWriteSynced()
    }
    previousFocusStoresByID = liveStoresByID
  }

  private func applyPendingProgrammaticFocus(for storeID: ObjectIdentifier) {
    if let match = orderedFocusRegistrations.first(where: {
      $0.registration.storeID == storeID && $0.registration.matchesCurrentProgrammaticValue()
    }) {
      _ = FocusStateMachine.step(
        state: &focusState, sequence: &focusSequence,
        event: .focus(SemanticNodeID(match.nodeID.rawValue))
      )
      return
    }
    guard let focused = focusState.focusedNodeID else { return }
    if let offscreen = offscreenFocus, offscreen.nodeID == focused {
      let regs = offscreen.focusRegistrations.filter { $0.storeID == storeID }
      if regs.contains(where: { $0.matchesCurrentProgrammaticValue() }) { return }
      if !regs.isEmpty {
        _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: .blur)
      }
      return
    }
    if focusRegistrationsByNodeID[NodeID(focused.rawValue)]?.contains(
      where: { $0.storeID == storeID }
    ) == true {
      _ = FocusStateMachine.step(state: &focusState, sequence: &focusSequence, event: .blur)
    }
  }

  private func syncFocusStoresFromHostFocus(preservedStoreIDs: Set<ObjectIdentifier> = []) {
    let focusedNodeID = focusState.focusedNodeID.map { NodeID($0.rawValue) }
    var syncedStores: Set<ObjectIdentifier> = []
    for entry in orderedFocusRegistrations {
      let storeID = entry.registration.storeID
      guard syncedStores.insert(storeID).inserted, !preservedStoreIDs.contains(storeID) else {
        continue
      }
      if let focusedNodeID,
        let focusedRegs = focusRegistrationsByNodeID[focusedNodeID],
        let matched = focusedRegs.first(where: { $0.storeID == storeID })
      {
        matched.syncMatchedFromHost()
      } else {
        entry.registration.store.syncUnfocusedFromHost()
      }
    }
    for (storeID, store) in previousFocusStoresByID
    where !syncedStores.contains(storeID) && !preservedStoreIDs.contains(storeID) {
      store.syncUnfocusedFromHost()
    }
  }
}
