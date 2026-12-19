internal import SerenaA11y
internal import SerenaCore
private import SerenaLayout
private import SerenaMotion
private import SerenaRuntime

extension SerenaAppHost {
  /// Follow keyboard traversal through ordinary scroll views. A list owns its virtual
  /// window and restores focus by row identity when its views remount.
  internal func revealKeyboardFocus(after previous: SemanticNodeID?, inDesktopBatch: Bool) async {
    let bucket = subtreeCache.scrollHost
    guard !bucket.scrollRegistrations.isEmpty, tables.offscreenFocus == nil,
      pointerArena.state.phase == .idle, let current = tables.focusState.focusedNodeID,
      let focus = current != previous ? current : pendingChoiceFocus(from: current),
      tables.isEffectivelyInteractive(focus, session: session, subtreeCache: subtreeCache)
    else { return }
    let tree = tables.semanticTree(session: session, subtreeCache: subtreeCache)
    var path: [FocusPlacement] = []
    var cursor: SemanticNodeID? = focus
    var scrolls = false
    for _ in 0..<tree.nodes.count {
      guard let current = cursor else { break }
      let id = NodeID(current.rawValue)
      guard let frame = session.lastLayoutRect(for: id) else { return }
      var placement = FocusPlacement(id: id, frame: frame)
      if current != focus, let registration = bucket.scrollRegistrations[id] {
        guard !registration.isIndexedList else { return }
        if let command = registration.pendingProxyScroll,
          registration.lastAppliedProxyRevision != command.revision
        {
          return
        }
        if let binding = registration.positionBinding,
          ScrollRuntimeCoordinator.needsProgrammaticApply(binding.wrappedValue, registration)
        {
          return
        }
        placement.axis = registration.axisLock
        placement.disabled = registration.scrollDisabled
        if !placement.disabled { scrolls = true }
      }
      path.append(placement)
      if current == tables.focusState.activeScopeID { break }
      cursor = tree.parent(of: current)
    }
    guard scrolls else { return }
    let changed = await session.pipeline.revealKeyboardFocus(
      along: path, deferUntilPresented: inDesktopBatch)
    guard !changed.isEmpty else { return }
    needsPresent = true
    for id in changed where bucket.scrollRegistrations[id]?.positionBinding != nil {
      await syncUserScrollPosition(for: id)
    }
    if !inDesktopBatch { await deliverScrollUpdates() }
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
  }

  /// Arrow navigation moves the group's focus binding before the next commit makes
  /// its newly selected option the tab stop.
  private func pendingChoiceFocus(from current: SemanticNodeID) -> SemanticNodeID? {
    guard let role = tables.storedSemanticTree.node(for: current)?.role,
      role == .radio || role == .tab,
      let pending = tables.focusRegistrationsByNodeID[NodeID(current.rawValue)]?.first(where: {
        $0.store.hasPendingProgrammaticWrite && !$0.matchesCurrentProgrammaticValue()
      }),
      let destination = tables.orderedFocusRegistrations.first(where: {
        $0.registration.storeID == pending.storeID
          && $0.registration.matchesCurrentProgrammaticValue()
      })
    else { return nil }
    return SemanticNodeID(destination.nodeID.rawValue)
  }
}

private struct FocusPlacement: Sendable {
  let id: NodeID
  let frame: LayoutRect
  var axis: ScrollAxisLock?
  var disabled = false
}

extension RenderPipeline {
  /// Apply inner scroll translations before checking outer viewports. Sample the current
  /// render offsets and perform all corrections in one actor turn.
  fileprivate func revealKeyboardFocus(
    along path: [FocusPlacement], deferUntilPresented: Bool
  ) -> [NodeID] {
    guard let target = path.first else { return [] }
    var origin = target.frame.origin
    var size = target.frame.size
    var changed: [NodeID] = []
    for item in path {
      if let axis = item.axis, let scroll = scrollGeometry(for: item.id) {
        var offset = scroll.contentOffset
        let local = origin - item.frame.origin - offset
        for i in 0..<2 {
          let viewport = scroll.containerSize[i]
          let extent = size[i]
          if item.disabled {
            // Only the part exposed by a fixed viewport can be revealed farther out.
            let start = max(0, local[i])
            let end = min(viewport, local[i] + extent)
            guard end > start else { return changed }
            origin[i] += start - local[i]
            size[i] = end - start
            continue
          }
          if (i == 0 && axis == .vertical) || (i == 1 && axis == .horizontal) { continue }
          let limit = scroll.contentSize[i] - viewport
          guard viewport > 0, extent > 0, limit > 0 else { continue }
          let start = local[i]
          let end = start + extent
          let margin = min(5, max(0, viewport - extent) * 0.5)
          if start >= 0 && end <= viewport { continue }
          if start <= 0 && end >= viewport { continue }
          let delta = start < 0 || extent > viewport ? start - margin : end + margin - viewport
          offset[i] = min(max(0, offset[i] + delta), limit)
        }
        if offset != scroll.contentOffset {
          setScrollOffset(for: item.id, offset: offset, deferUntilPresented: deferUntilPresented)
          changed.append(item.id)
        }
        origin -= offset
      }
      if let translation = presentedNode(for: item.id)?.offset {
        origin += SIMD2(Float(translation.x), Float(translation.y))
      }
    }
    return changed
  }
}
