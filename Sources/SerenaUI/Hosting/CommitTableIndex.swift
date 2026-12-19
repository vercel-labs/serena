internal import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

internal struct PendingSemanticSnapshot {
  let rootID: SemanticNodeID
  let directSpecs: [SemanticNodeSpec]
  let cachedSubtreeTokens: [UInt64]
}

internal struct CommitTableSummary {
  let hasFocusableOrModal: Bool
  let semanticSnapshot: PendingSemanticSnapshot
}

/// `@AppActor` collaborator owning per-commit lookup tables, incremental live-node/key indices,
/// focus registrations, and lazy `SemanticTree` materialization for a `SerenaAppHost`.
@AppActor
internal final class CommitTableIndex {
  internal var floatingPointerScope: SemanticNodeID?
  internal var popoverFocusTarget: SemanticNodeID?
  internal var menuDrag: MenuDragSource?
  internal var pointerIndex: PointerHitIndex?
  internal var storedSemanticTree = SemanticTree(rootID: SemanticNodeID(1)) {
    didSet { pointerIndex = nil }
  }
  internal var semanticTreeNeedsRebuild = false
  internal var pendingSemanticSnapshot: PendingSemanticSnapshot?
  internal var cachedLiveNodeIDs: Set<NodeID> = []
  internal var previousTableTokens: [UInt64] = []
  internal var previousTableTokenSet: Set<UInt64> = []
  internal var previousDirectLiveNodeIDs: [NodeID] = []
  internal var previousDirectKeys: [String] = []
  internal var previousTablesByToken: [UInt64: PreviousSubtreeTableSummary] = [:]
  internal var hasDuplicateTableKeys = false
  internal var hasDuplicateLiveNodeIDs = false
  internal var actionsByNodeID: [NodeID: ActionRecord] = [:]
  internal var keyToNodeID: [String: NodeID] = [:]
  internal var focusRegistrationsByNodeID: [NodeID: [FocusBindingRegistration]] = [:]
  internal var orderedFocusRegistrations:
    [(nodeID: NodeID, registration: FocusBindingRegistration)] = []
  internal var previousFocusStoresByID: [ObjectIdentifier: any AnyFocusBindingStore] = [:]
  internal var orderedWindowInputNodeIDs: [NodeID] = []
  internal var hasHoverHandlers = false
  internal var hasScrollHandlers = false
  internal var hasSwipeHandlers = false
  internal var virtualScrollNodeIDs: [NodeID] = []
  internal var dragRegions: (scope: SemanticNodeID?, viewport: SIMD2<Float>, rects: [LayoutRect])?
  internal var orderedSelectableTextNodeIDs: [NodeID] = []
  internal var orderedWindowDragRegionNodeIDs: [NodeID] = []
  internal var inlineLinkActionsBySemanticID: [SemanticNodeID: @AppActor () -> Void] = [:]
  internal var focusState = FocusMachineState()
  internal var focusSequence = AttemptSequence()
  internal var offscreenFocus: OffscreenFocusRecord?
  internal var showsFocusRing = true

  internal var effectiveFocusedNodeID: SemanticNodeID? {
    focusState.focusedNodeID ?? offscreenFocus?.nodeID
  }

  internal func semanticTree(
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) -> SemanticTree {
    if semanticTreeNeedsRebuild {
      materializeSemanticTree(session: session, subtreeCache: subtreeCache)
    }
    return storedSemanticTree
  }

  internal func collect(
    from rootNode: LoweredNode,
    subtreeCache: SubtreeCacheStore,
    lifecycle: LifecycleCoordinator,
    geometry: GeometryPreferenceStore,
    gestureHost: GestureHostState,
    nativeSurfaceState: NativeSurfaceHostState,
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) -> CommitTableSummary {
    resetForCommit(
      subtreeCache: subtreeCache,
      lifecycle: lifecycle,
      geometry: geometry,
      gestureHost: gestureHost,
      nativeSurfaceState: nativeSurfaceState
    )
    var directLiveNodeIDs: [NodeID] = []
    var directKeys: [(key: String, nodeID: NodeID)] = []
    var directSemanticSpecs: [SemanticNodeSpec] = []
    var currentTokens: [UInt64] = []
    var currentTokenSet: Set<UInt64> = []
    var currentTablesByToken: [UInt64: PreviousSubtreeTableSummary] = [:]
    var treeHasFocusableOrModal = false

    var stack: [(node: LoweredNode, isMask: Bool)] = [(rootNode, false)]
    while let current = stack.popLast() {
      let node = current.node
      if let page = node.extras?.inactivePage {
        directLiveNodeIDs.append(contentsOf: page.liveIDs)
        for entry in page.lifecycles { lifecycle.record(nodeID: entry.nodeID, spec: entry.spec) }
        if !current.isMask { nativeSurfaceState.mountedSurfaces.append(contentsOf: page.surfaces) }
        continue
      }
      let token = node.subtreeCacheID
      if !current.isMask && token != 0, let tables = subtreeCache.tablesByToken[token] {
        if currentTokenSet.insert(token).inserted {
          currentTokens.append(token)
          currentTablesByToken[token] = tables.summary
        } else {
          hasDuplicateLiveNodeIDs = true
          hasDuplicateTableKeys = true
        }
        applyCachedSubtreeTables(
          tables, lifecycle: lifecycle, geometry: geometry, gestureHost: gestureHost,
          nativeSurfaceState: nativeSurfaceState, matchedEntries: &matchedEntries
        )
        if tables.hasFocusableOrModal { treeHasFocusableOrModal = true }
        continue
      }

      collectSingleNodeTables(
        node: node, isMask: current.isMask, lifecycle: lifecycle, geometry: geometry,
        gestureHost: gestureHost, nativeSurfaceState: nativeSurfaceState,
        directLiveNodeIDs: &directLiveNodeIDs, directKeys: &directKeys,
        directSemanticSpecs: &directSemanticSpecs, matchedEntries: &matchedEntries,
        treeHasFocusableOrModal: &treeHasFocusableOrModal
      )
      for maskNode in node.maskNodes.reversed() { stack.append((maskNode, true)) }
      for child in node.children.reversed() { stack.append((child, current.isMask)) }
    }

    reconcileIncrementalLiveIDsAndKeys(
      directLiveNodeIDs: directLiveNodeIDs, directKeys: directKeys,
      currentTokens: currentTokens, currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    return CommitTableSummary(
      hasFocusableOrModal: treeHasFocusableOrModal,
      semanticSnapshot: PendingSemanticSnapshot(
        rootID: rootNode.semantic.id, directSpecs: directSemanticSpecs,
        cachedSubtreeTokens: currentTokens
      )
    )
  }

  private func resetForCommit(
    subtreeCache: SubtreeCacheStore,
    lifecycle: LifecycleCoordinator,
    geometry: GeometryPreferenceStore,
    gestureHost: GestureHostState,
    nativeSurfaceState: NativeSurfaceHostState
  ) {
    actionsByNodeID.removeAll(keepingCapacity: true)
    focusRegistrationsByNodeID.removeAll(keepingCapacity: true)
    orderedFocusRegistrations.removeAll(keepingCapacity: true)
    orderedWindowInputNodeIDs.removeAll(keepingCapacity: true)
    hasHoverHandlers = false
    hasScrollHandlers = false
    hasSwipeHandlers = false
    virtualScrollNodeIDs.removeAll(keepingCapacity: true)
    dragRegions = nil
    orderedSelectableTextNodeIDs.removeAll(keepingCapacity: true)
    orderedWindowDragRegionNodeIDs.removeAll(keepingCapacity: true)
    lifecycle.resetForCommit()
    geometry.resetForCommit()
    nativeSurfaceState.resetForCommit()
    gestureHost.resetForCommit()
    subtreeCache.previouslyMountedNodeIDs = []
  }

  private func collectSingleNodeTables(
    node: LoweredNode,
    isMask: Bool,
    lifecycle: LifecycleCoordinator,
    geometry: GeometryPreferenceStore,
    gestureHost: GestureHostState,
    nativeSurfaceState: NativeSurfaceHostState,
    directLiveNodeIDs: inout [NodeID],
    directKeys: inout [(key: String, nodeID: NodeID)],
    directSemanticSpecs: inout [SemanticNodeSpec],
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)],
    treeHasFocusableOrModal: inout Bool
  ) {
    let id = node.descriptor.id
    directLiveNodeIDs.append(id)
    if !isMask {
      let sem = node.semantic
      directSemanticSpecs.append(sem)
      if sem.states.contains(.focusable) || sem.states.contains(.modal) {
        treeHasFocusableOrModal = true
      }
    }
    if let action = node.action {
      registerInput(action, id: id)
      if action.isTextSelectable && !action.disabled {
        orderedSelectableTextNodeIDs.append(id)
      }
      if action.isWindowDragRegion && !isMask && !node.semantic.states.contains(.hidden)
        && node.descriptor.style.display != .none && !node.descriptor.visual.isVisuallyHidden
      {
        orderedWindowDragRegionNodeIDs.append(id)
      }
      if !action.textLinkRanges.isEmpty && !action.disabled {
        treeHasFocusableOrModal = true
      }
      if let reorderItem = action.reorderItem {
        gestureHost.reorderItemsByContainerID[reorderItem.containerID, default: []].append(id)
      }
      if !action.disabled, let shortcut = action.keyboardShortcut,
        let handler =
          action.primaryActivationHandler
          ?? CachedSubtreeTables.firstDescendantPressAction(in: node)
      {
        gestureHost.orderedKeyboardShortcuts.append((nodeID: id, shortcut: shortcut))
        gestureHost.shortcutActionByNodeID[id] = handler
      }
    }
    if let key = node.descriptor.key { directKeys.append((key: key, nodeID: id)) }
    if let semKey = node.semantic.key { directKeys.append((key: semKey, nodeID: id)) }
    if !node.focusRegistrations.isEmpty {
      focusRegistrationsByNodeID[id, default: []].append(contentsOf: node.focusRegistrations)
      for reg in node.focusRegistrations {
        orderedFocusRegistrations.append((nodeID: id, registration: reg))
      }
    }
    if let lc = node.lifecycle { lifecycle.record(nodeID: id, spec: lc) }
    if let report = node.geometryReaderReport {
      geometry.geometryReaderReportsByNodeID[id] = report
    }
    if !node.geometryChangeObservers.isEmpty {
      geometry.orderedGeometryObservers.append(
        (nodeID: id, observers: node.geometryChangeObservers)
      )
    }
    if let matched = node.matchedGeometry { matchedEntries.append((nodeID: id, spec: matched)) }
    if let reorderContainer = node.reorderContainer {
      gestureHost.reorderContainersByID[reorderContainer.containerID] = reorderContainer
    }
    if let nativeSurface = node.nativeSurface, !isMask {
      nativeSurfaceState.mountedSurfaces.append(nativeSurface)
    }
  }

  private func applyCachedSubtreeTables(
    _ tables: CachedSubtreeTables,
    lifecycle: LifecycleCoordinator,
    geometry: GeometryPreferenceStore,
    gestureHost: GestureHostState,
    nativeSurfaceState: NativeSurfaceHostState,
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) {
    for entry in tables.actions { registerInput(entry.action, id: entry.nodeID) }
    if !tables.selectableTextNodeIDs.isEmpty {
      orderedSelectableTextNodeIDs.append(contentsOf: tables.selectableTextNodeIDs)
    }
    if !tables.windowDragRegionNodeIDs.isEmpty {
      orderedWindowDragRegionNodeIDs.append(contentsOf: tables.windowDragRegionNodeIDs)
    }
    for entry in tables.focusRegistrations {
      focusRegistrationsByNodeID[entry.nodeID, default: []].append(contentsOf: entry.registrations)
      for reg in entry.registrations {
        orderedFocusRegistrations.append((nodeID: entry.nodeID, registration: reg))
      }
    }
    for entry in tables.lifecycles { lifecycle.record(nodeID: entry.nodeID, spec: entry.spec) }
    for entry in tables.geometryReaderReports {
      geometry.geometryReaderReportsByNodeID[entry.nodeID] = entry.report
    }
    if !tables.geometryChangeObservers.isEmpty {
      geometry.orderedGeometryObservers.append(contentsOf: tables.geometryChangeObservers)
    }
    if !tables.matchedEntries.isEmpty { matchedEntries.append(contentsOf: tables.matchedEntries) }
    for entry in tables.reorderContainers {
      gestureHost.reorderContainersByID[entry.containerID] = entry.spec
    }
    for entry in tables.reorderItems {
      gestureHost.reorderItemsByContainerID[entry.containerID, default: []].append(entry.nodeID)
    }
    for entry in tables.keyboardShortcuts {
      gestureHost.orderedKeyboardShortcuts.append((nodeID: entry.nodeID, shortcut: entry.shortcut))
      gestureHost.shortcutActionByNodeID[entry.nodeID] = entry.handler
    }
    if !tables.nativeSurfaces.isEmpty {
      nativeSurfaceState.mountedSurfaces.append(contentsOf: tables.nativeSurfaces)
    }
  }
}

// MARK: - Incremental Live IDs, Keys, & Semantic Tree Materialization

extension CommitTableIndex {
  private func reconcileIncrementalLiveIDsAndKeys(
    directLiveNodeIDs: [NodeID],
    directKeys: [(key: String, nodeID: NodeID)],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    reconcileLiveIDs(
      directLiveNodeIDs: directLiveNodeIDs,
      currentTokens: currentTokens,
      currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    reconcileKeys(
      directKeys: directKeys,
      currentTokens: currentTokens,
      currentTokenSet: currentTokenSet,
      currentTablesByToken: currentTablesByToken
    )
    previousTableTokens = currentTokens
    previousTableTokenSet = currentTokenSet
    previousDirectLiveNodeIDs = directLiveNodeIDs
    previousDirectKeys = directKeys.map(\.key)
    previousTablesByToken = currentTablesByToken
  }

  private func reconcileLiveIDs(
    directLiveNodeIDs: [NodeID],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    if !hasDuplicateLiveNodeIDs {
      for id in previousDirectLiveNodeIDs { cachedLiveNodeIDs.remove(id) }
      for oldToken in previousTableTokens where !currentTokenSet.contains(oldToken) {
        if let oldTables = previousTablesByToken[oldToken] {
          for id in oldTables.liveNodeIDs { cachedLiveNodeIDs.remove(id) }
        }
      }
      var collision = false
      for newToken in currentTokens where !previousTableTokenSet.contains(newToken) {
        if let tables = currentTablesByToken[newToken] {
          for id in tables.liveNodeIDs where !cachedLiveNodeIDs.insert(id).inserted {
            collision = true
          }
        }
      }
      for id in directLiveNodeIDs where !cachedLiveNodeIDs.insert(id).inserted {
        collision = true
      }
      if !collision { return }
      hasDuplicateLiveNodeIDs = true
    }

    cachedLiveNodeIDs.removeAll(keepingCapacity: true)
    var sawDuplicate = false
    for token in currentTokens {
      if let tables = currentTablesByToken[token] {
        for id in tables.liveNodeIDs where !cachedLiveNodeIDs.insert(id).inserted {
          sawDuplicate = true
        }
      }
    }
    for id in directLiveNodeIDs where !cachedLiveNodeIDs.insert(id).inserted {
      sawDuplicate = true
    }
    hasDuplicateLiveNodeIDs = sawDuplicate
  }

  private func reconcileKeys(
    directKeys: [(key: String, nodeID: NodeID)],
    currentTokens: [UInt64],
    currentTokenSet: Set<UInt64>,
    currentTablesByToken: [UInt64: PreviousSubtreeTableSummary]
  ) {
    if !hasDuplicateTableKeys {
      for key in previousDirectKeys { keyToNodeID.removeValue(forKey: key) }
      for oldToken in previousTableTokens where !currentTokenSet.contains(oldToken) {
        if let oldTables = previousTablesByToken[oldToken] {
          for entry in oldTables.keys { keyToNodeID.removeValue(forKey: entry.key) }
        }
      }
      var keyCollision = false
      for newToken in currentTokens where !previousTableTokenSet.contains(newToken) {
        if let tables = currentTablesByToken[newToken] {
          for entry in tables.keys {
            if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
              existing != entry.nodeID
            {
              keyCollision = true
            }
          }
        }
      }
      for entry in directKeys {
        if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
          existing != entry.nodeID
        {
          keyCollision = true
        }
      }
      if !keyCollision { return }
      hasDuplicateTableKeys = true
    }

    keyToNodeID.removeAll(keepingCapacity: true)
    var sawDuplicate = false
    for token in currentTokens {
      if let tables = currentTablesByToken[token] {
        for entry in tables.keys {
          if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
            existing != entry.nodeID
          {
            sawDuplicate = true
          }
        }
      }
    }
    for entry in directKeys {
      if let existing = keyToNodeID.updateValue(entry.nodeID, forKey: entry.key),
        existing != entry.nodeID
      {
        sawDuplicate = true
      }
    }
    hasDuplicateTableKeys = sawDuplicate
  }

  internal func materializeSemanticTree(
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    guard semanticTreeNeedsRebuild else { return }
    semanticTreeNeedsRebuild = false
    guard let snapshot = pendingSemanticSnapshot else { return }
    let built = buildSemanticTree(
      from: snapshot,
      session: session,
      subtreeCache: subtreeCache,
      focusedNodeID: focusState.focusedNodeID
    )
    storedSemanticTree = built
    focusState.tree = built
    pendingSemanticSnapshot = nil
  }

  internal func buildSemanticTree(
    from snapshot: PendingSemanticSnapshot,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    focusedNodeID: SemanticNodeID?
  ) -> SemanticTree {
    inlineLinkActionsBySemanticID.removeAll(keepingCapacity: true)
    var map: [SemanticNodeID: SemanticNode] = [:]
    map.reserveCapacity(cachedLiveNodeIDs.count)
    for spec in snapshot.directSpecs {
      appendSemanticNode(from: spec, session: session, into: &map)
    }
    for token in snapshot.cachedSubtreeTokens {
      if let tables = subtreeCache.tablesByToken[token] {
        tables.forEachNonMaskSemanticSpec { spec in
          appendSemanticNode(from: spec, session: session, into: &map)
        }
      }
    }
    return SemanticTree(rootID: snapshot.rootID, focusedID: focusedNodeID, nodes: map)
  }

  private func appendSemanticNode(
    from spec: SemanticNodeSpec,
    session: AppSession,
    into map: inout [SemanticNodeID: SemanticNode]
  ) {
    let nodeID = NodeID(spec.id.rawValue)
    guard !session.isCustomChildHidden(nodeID) else { return }
    let bounds = session.lastLayoutRect(for: nodeID) ?? .zero
    var childIDs = spec.childIDs.filter { !session.isCustomChildHidden(NodeID($0.rawValue)) }
    if spec.role != .link,
      let record = actionsByNodeID[nodeID],
      !record.disabled,
      !record.textLinkRanges.isEmpty
    {
      let text = session.committedText(for: nodeID) ?? ""
      let origin = session.textContentOrigin(for: nodeID) ?? SIMD2(bounds.x, bounds.y)
      for (idx, link) in record.textLinkRanges.enumerated() where link.isDestination {
        let linkSemID = TextSelectionCoordinator.inlineLinkSemanticID(parent: nodeID, index: idx)
        let rects = session.textSelectionRects(nodeID: nodeID, range: link.range)
        let linkBounds = Self.unionGlyphRects(rects, origin: origin, fallback: bounds)
        let linkLabel = TextSelectionCoordinator.utf8Slice(of: text, range: link.range)
        map[linkSemID] = SemanticNode(
          id: linkSemID,
          key: nil,
          role: .link,
          label: linkLabel.isEmpty ? link.url : linkLabel,
          value: link.url,
          description: nil,
          bounds: linkBounds,
          states: [.focusable],
          supportedActions: [.press, .focus, .blur],
          liveRegion: .off,
          setIndex: nil,
          setSize: nil,
          textSelection: nil,
          provenance: spec.provenance,
          children: []
        )
        let url = link.url
        let onOpen = link.onOpen
        inlineLinkActionsBySemanticID[linkSemID] = { onOpen?(url) }
        childIDs.append(linkSemID)
      }
    }
    map[spec.id] = SemanticNode(
      id: spec.id,
      key: spec.key,
      role: spec.role,
      label: spec.label,
      value: spec.value,
      description: spec.description,
      bounds: bounds,
      states: spec.states,
      supportedActions: spec.supportedActions,
      liveRegion: spec.liveRegion,
      setIndex: spec.setIndex,
      setSize: spec.setSize,
      textSelection: spec.textSelection,
      textLayout: EditableTextAccessibility.layout(
        for: spec, bounds: bounds, record: actionsByNodeID[nodeID], session: session),
      provenance: spec.provenance,
      children: childIDs
    )
  }

  private static func unionGlyphRects(
    _ rects: [LayoutRect],
    origin: SIMD2<Float>,
    fallback: LayoutRect
  ) -> LayoutRect {
    guard let first = rects.first else { return fallback }
    var minX = origin.x + first.x
    var minY = origin.y + first.y
    var maxX = minX + first.width
    var maxY = minY + first.height
    for rect in rects.dropFirst() {
      let rx = origin.x + rect.x
      let ry = origin.y + rect.y
      minX = min(minX, rx)
      minY = min(minY, ry)
      maxX = max(maxX, rx + rect.width)
      maxY = max(maxY, ry + rect.height)
    }
    return LayoutRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
  }
}
