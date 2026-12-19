import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

/// `@RenderActor`-owned retained scene tree holding committed & exiting node payloads,
/// incremental commit reconciliation, loop attachments, live wake bindings, and hit-test picking.
@RenderActor
internal final class RetainedSceneTree {
  internal nonisolated static let unclippedLayoutRect = LayoutRect(
    x: -1e6, y: -1e6, width: 2e6, height: 2e6
  )

  internal private(set) var payloadsByID = PayloadTable()
  internal private(set) var glass = GlassTransitions()
  internal var lastPresentedByID: [NodeID: PresentedNode] = [:]
  internal var rootNodeID: NodeID?
  internal var committedNodeIDs: Set<NodeID> = []
  internal var committedOrder: [NodeID] = []
  internal var committedOrderValid: Bool = true
  internal var exitingNodeIDs: [NodeID] = []
  internal var latestHitEntries: [HitEntry] = []
  internal var hitEntriesNeedRebuild: Bool = false
  internal var nextHitsScratch: [HitEntry] = []
  internal var activeLoopNodeIDs: Set<MotionNodeID> = []
  private var liveWakeRegistry: LiveWakeRegistry?

  internal func setLiveWakeHandler(_ handler: (@Sendable () -> Void)?) {
    liveWakeRegistry = nil
    guard let handler else { return }
    liveWakeRegistry = LiveWakeRegistry(handler: handler)
    liveWakeRegistry?.retain(payloadsByID.values.span)
  }

  internal func hitEntries(viewport: SIMD2<Float>, scroll: ScrollCoordinator) -> [HitEntry] {
    rebuildCommittedHitEntriesIfNeeded(viewport: viewport, scroll: scroll)
    return latestHitEntries
  }

  internal func pick(
    at point: SIMD2<Float>, viewport: SIMD2<Float>, scroll: ScrollCoordinator
  ) -> PickResult {
    rebuildCommittedHitEntriesIfNeeded(viewport: viewport, scroll: scroll)
    guard point.x.isFinite && point.y.isFinite else {
      return PickResult(point: point, hits: [])
    }
    var hits: [PickHit] = []
    for entry in latestHitEntries.reversed() where entry.contains(point) {
      hits.append(PickHit(entry))
    }
    return PickResult(point: point, hits: hits)
  }

  internal func applyFullCommit(
    nodes: [PresentedNodePayload],
    hitEntries: [HitEntry],
    targets: [SceneTargetNode],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    animateInsertions: Bool,
    exitAnimation: MotionAnimationSpec?,
    completionTokens: [UInt64],
    at timestamp: Double,
    motionScene: inout MotionScene,
    scroll: ScrollCoordinator
  ) {
    let previousOrder = committedOrderValid ? committedOrder : priorOrder(of: committedNodeIDs)
    let previousExiting = exitingNodeIDs
    updateCommittedPayloads(nodes, full: true, scroll: scroll, motionScene: motionScene)
    snapshotRemovedAndActiveNodesBeforeCommit(
      previousOrder: previousOrder, previousExiting: previousExiting,
      motionScene: motionScene, scroll: scroll
    )
    motionScene.commit(
      targets: targets,
      at: timestamp,
      animateInsertions: animateInsertions,
      exitAnimation: exitAnimation,
      completionTokens: completionTokens
    )
    glass.reconcile(payloads: payloadsByID, motion: motionScene)
    reconcileLoopAttachments(
      loopAttachments, isIncremental: false, updatedNodeIDs: [], removedNodeIDs: [],
      at: timestamp, motionScene: &motionScene
    )
    _ = motionScene.drainExitedNodes()
    rebuildExitingOrder(
      previousOrder: previousOrder, previousExiting: previousExiting,
      motionScene: motionScene, scroll: scroll
    )
    if hitEntries.isEmpty && !committedOrder.isEmpty {
      latestHitEntries.removeAll(keepingCapacity: true)
      hitEntriesNeedRebuild = true
    } else {
      latestHitEntries = hitEntries
      hitEntriesNeedRebuild = false
    }
  }

  internal func applyIncrementalCommit(
    rootNodeID newRootID: NodeID?,
    nodes: [PresentedNodePayload],
    removedIDs: [NodeID],
    targets: [SceneTargetNode],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    animateInsertions: Bool,
    exitAnimation: MotionAnimationSpec?,
    completionTokens: [UInt64],
    at timestamp: Double,
    motionScene: inout MotionScene,
    scroll: ScrollCoordinator
  ) {
    // Delta membership is unordered. Fence both exit scheduling and drawing to the prior tree.
    let removedIDs = removedIDs.count > 1 ? priorOrder(of: Set(removedIDs)) : removedIDs
    rootNodeID = newRootID

    for id in removedIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
      committedNodeIDs.remove(id)
    }
    for id in exitingNodeIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in scroll.containerIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }

    updateCommittedPayloads(nodes, full: false, scroll: scroll, motionScene: motionScene)

    let removedMotionIDs: [MotionNodeID] =
      removedIDs.isEmpty ? [] : removedIDs.map(\.motionID)
    motionScene.commitDelta(
      updatedTargets: targets,
      removedIDs: removedMotionIDs,
      at: timestamp,
      animateInsertions: animateInsertions,
      exitAnimation: exitAnimation,
      completionTokens: completionTokens
    )
    glass.reconcile(payloads: payloadsByID, motion: motionScene)
    reconcileLoopAttachments(
      loopAttachments,
      isIncremental: true,
      updatedNodeIDs: nodes.map(\.nodeID),
      removedNodeIDs: removedIDs,
      at: timestamp,
      motionScene: &motionScene
    )
    _ = motionScene.drainExitedNodes()

    reconcileIncrementalExiting(
      removedIDs: removedIDs, motionScene: motionScene, scroll: scroll
    )
    hitEntriesNeedRebuild = true
  }

  internal func removeUnmountedNodes(_ exited: [MotionNodeID], scroll: ScrollCoordinator) {
    guard !exited.isEmpty else { return }
    for mid in exited {
      activeLoopNodeIDs.remove(mid)
    }
    let removedSet = Set(exited.map { NodeID($0.rawValue) })
    exitingNodeIDs.removeAll { removedSet.contains($0) }
    pruneUnreachablePayloads(scroll: scroll)
  }

  internal func resolvePresented(
    for payload: PresentedNodePayload,
    inExitingSubtree: Bool,
    motionScene: borrowing MotionScene,
    hasScrollContainers: Bool
  ) -> (PresentedNode, Bool)? {
    if var live = motionScene.presentedNode(id: payload.nodeID.motionID) {
      guard glass.resolve(&live, payload: payload, motion: motionScene) else { return nil }
      if !exitingNodeIDs.isEmpty || hasScrollContainers {
        lastPresentedByID[payload.nodeID] = live
      }
      return (live, true)
    }
    guard inExitingSubtree else { return nil }
    if var cached = lastPresentedByID[payload.nodeID] {
      cached.phase = .exiting
      return (cached, false)
    }
    let visual = payload.visual
    let radii = visual.cornerRadii
    let fallback = PresentedNode(
      id: payload.nodeID.motionID,
      rect: payload.layoutRect,
      opacity: Double(visual.opacity),
      scale: SIMD2(Double(visual.scale.x), Double(visual.scale.y)),
      rotation: Double(visual.rotationRadians),
      offset: SIMD2(Double(visual.offset.x), Double(visual.offset.y)),
      cornerRadii: SIMD4(Double(radii.x), Double(radii.y), Double(radii.z), Double(radii.w)),
      blur: Double(visual.layerBlurSigma),
      backdropBlur: Double(visual.backdropBlurSigma),
      fill: visual.background,
      borderColor: visual.borderColor,
      borderWidth: Double(visual.borderWidth),
      shadowColor: visual.shadowColor,
      shadowSigma: Double(visual.shadowSigma),
      shadowOffset: SIMD2(Double(visual.shadowOffset.x), Double(visual.shadowOffset.y)),
      phase: .exiting
    )
    return (fallback, false)
  }

  internal func partitionExitingNodes() -> ([NodeID: [NodeID]], [NodeID]) {
    guard !exitingNodeIDs.isEmpty else { return ([:], []) }
    var byParent: [NodeID: [NodeID]] = [:]
    var roots: [NodeID] = []
    let exitingSet = Set(exitingNodeIDs)
    for id in exitingNodeIDs {
      guard let payload = payloadsByID[id] else { continue }
      if let parentID = payload.parentID, committedNodeIDs.contains(parentID) {
        let parentPayload = payloadsByID[parentID]
        if parentPayload?.childIDs.contains(id) != true
          && parentPayload?.maskChildIDs.contains(id) != true
        {
          byParent[parentID, default: []].append(id)
        }
      } else if let parentID = payload.parentID,
        exitingSet.contains(parentID),
        payloadsByID[parentID]?.childIDs.contains(id) == true
          || payloadsByID[parentID]?.maskChildIDs.contains(id) == true
      {
        continue
      } else {
        roots.append(id)
      }
    }
    return (byParent, roots)
  }

  internal func orderedChildIDs(
    for payload: PresentedNodePayload,
    exitingChildren: [NodeID]?
  ) -> [NodeID]? {
    let exitingCount = exitingChildren?.count ?? 0
    let totalCount = payload.childIDs.count + exitingCount
    guard totalCount > 1 else { return nil }
    var hasNonZeroZ = false
    for childID in payload.childIDs where resolvedZIndex(for: childID) != 0.0 {
      hasNonZeroZ = true
      break
    }
    if !hasNonZeroZ, let exitingChildren {
      for childID in exitingChildren where resolvedZIndex(for: childID) != 0.0 {
        hasNonZeroZ = true
        break
      }
    }
    guard hasNonZeroZ else { return nil }
    var entries: [(order: Int, zIndex: Float, id: NodeID)] = []
    entries.reserveCapacity(totalCount)
    var index = 0
    for childID in payload.childIDs {
      entries.append((order: index, zIndex: resolvedZIndex(for: childID), id: childID))
      index += 1
    }
    if let exitingChildren {
      for childID in exitingChildren {
        entries.append((order: index, zIndex: resolvedZIndex(for: childID), id: childID))
        index += 1
      }
    }
    entries.sort { lhs, rhs in
      lhs.zIndex != rhs.zIndex ? lhs.zIndex < rhs.zIndex : lhs.order < rhs.order
    }
    return entries.map(\.id)
  }

  private func resolvedZIndex(for nodeID: NodeID) -> Float {
    guard let z = payloadsByID[nodeID]?.visual.zIndex, z.isFinite else { return 0.0 }
    return z == 0.0 ? 0.0 : z
  }
}

extension RetainedSceneTree {
  private func priorOrder(of ids: Set<NodeID>) -> [NodeID] {
    if committedOrderValid { return committedOrder.filter(ids.contains) }
    var stack = rootNodeID.map { [$0] } ?? []
    var seen: Set<NodeID> = []
    var order: [NodeID] = []
    order.reserveCapacity(ids.count)
    while order.count < ids.count, let id = stack.popLast() {
      guard let payload = payloadsByID[id], seen.insert(id).inserted else { continue }
      if ids.contains(id) { order.append(id) }
      stack.append(contentsOf: payload.maskChildIDs.reversed())
      stack.append(contentsOf: payload.childIDs.reversed())
    }
    guard order.count < ids.count else { return order }
    return order + ids.subtracting(seen).sorted { $0.rawValue < $1.rawValue }
  }

  private func updateCommittedPayloads(
    _ nodes: [PresentedNodePayload], full: Bool,
    scroll: ScrollCoordinator, motionScene: borrowing MotionScene
  ) {
    committedOrderValid = full
    if full {
      rootNodeID = nodes.first?.nodeID
      committedOrder.removeAll(keepingCapacity: true)
      committedOrder.reserveCapacity(nodes.count)
      committedNodeIDs.removeAll(keepingCapacity: true)
      committedNodeIDs.reserveCapacity(nodes.count)
      if payloadsByID.capacity < nodes.count { payloadsByID.reserveCapacity(nodes.count) }
    }
    liveWakeRegistry?.retain(nodes.span)
    for payload in nodes {
      let id = payload.nodeID
      if full { committedOrder.append(id) }
      committedNodeIDs.insert(id)
      let installed = resolvingCanvas(payload, motionScene: motionScene)
      glass.update(installed)
      if let prior = payloadsByID.updateValue(installed) { liveWakeRegistry?.release(prior) }
      scroll.reconcile(for: id, spec: payload.scrollSpec)
    }
  }

  private func snapshotRemovedAndActiveNodesBeforeCommit(
    previousOrder: [NodeID],
    previousExiting: [NodeID],
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator
  ) {
    for id in previousOrder where !committedNodeIDs.contains(id) {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in previousExiting {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
    for id in scroll.containerIDs {
      if let presented = motionScene.presentedNode(id: id.motionID) {
        lastPresentedByID[id] = presented
      }
    }
  }

  private func rebuildExitingOrder(
    previousOrder: [NodeID],
    previousExiting: [NodeID],
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator
  ) {
    guard motionScene.exitingCount > 0 else {
      exitingNodeIDs.removeAll(keepingCapacity: true)
      pruneUnreachablePayloads(scroll: scroll)
      return
    }
    var nextExiting: [NodeID] = []
    var seen: Set<NodeID> = []
    collectStillExiting(
      from: previousOrder, motionScene: motionScene, seen: &seen, into: &nextExiting
    )
    collectStillExiting(
      from: previousExiting, motionScene: motionScene, seen: &seen, into: &nextExiting
    )
    exitingNodeIDs = nextExiting
    pruneUnreachablePayloads(scroll: scroll)
  }

  private func reconcileIncrementalExiting(
    removedIDs: [NodeID],
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator
  ) {
    if motionScene.exitingCount == 0 {
      for id in removedIDs where !committedNodeIDs.contains(id) {
        removePayload(for: id, scroll: scroll)
      }
      // An exit can settle or reverse during a commit. Its retained descendants may
      // have disappeared from the app tree several commits before this delta.
      exitingNodeIDs.removeAll(keepingCapacity: true)
      pruneUnreachablePayloads(scroll: scroll)
      return
    }
    var nextExiting: [NodeID] = []
    var seen: Set<NodeID> = []
    collectStillExiting(
      from: removedIDs, motionScene: motionScene, seen: &seen, into: &nextExiting
    )
    collectStillExiting(
      from: exitingNodeIDs, motionScene: motionScene, seen: &seen, into: &nextExiting
    )
    exitingNodeIDs = nextExiting
    pruneUnreachablePayloads(scroll: scroll)
  }

  private func collectStillExiting(
    from candidates: [NodeID],
    motionScene: borrowing MotionScene,
    seen: inout Set<NodeID>,
    into result: inout [NodeID]
  ) {
    for candidate in candidates where !committedNodeIDs.contains(candidate) {
      guard seen.insert(candidate).inserted,
        motionScene.phase(of: candidate.motionID) == .exiting,
        payloadsByID[candidate] != nil
      else {
        continue
      }
      result.append(candidate)
    }
  }

  private func pruneUnreachablePayloads(scroll: ScrollCoordinator) {
    if exitingNodeIDs.isEmpty && payloadsByID.count == committedNodeIDs.count { return }
    var retained = committedNodeIDs
    var stack = exitingNodeIDs
    while let current = stack.popLast() {
      guard retained.insert(current).inserted else { continue }
      if let payload = payloadsByID[current] {
        for childID in payload.childIDs where !retained.contains(childID) {
          stack.append(childID)
        }
        for maskID in payload.maskChildIDs where !retained.contains(maskID) {
          stack.append(maskID)
        }
      }
    }
    let stalePayloads = payloadsByID.keys.filter { !retained.contains($0) }
    for id in stalePayloads { removePayload(for: id, scroll: scroll) }
  }

  private func removePayload(for id: NodeID, scroll: ScrollCoordinator) {
    if let prior = payloadsByID.removeValue(forKey: id) { liveWakeRegistry?.release(prior) }
    glass.remove(id)
    scroll.remove(for: id)
    lastPresentedByID.removeValue(forKey: id)
    activeLoopNodeIDs.remove(id.motionID)
  }

  /// Retained exit payloads outlive the app's outline generation. Append their referenced
  /// records after the current commit's prefix, sharing a single mapping across the subtree.
  internal func preservingExitOutlines(
    _ incoming: WindfoilOutlineStore?,
    from installed: WindfoilOutlineStore?,
    stablePrefixCount: Int
  ) -> WindfoilOutlineStore? {
    guard !exitingNodeIDs.isEmpty, let installed, installed.records.count > stablePrefixCount
    else { return incoming }
    var result = incoming ?? WindfoilOutlineStore()
    var indices: [Int: Int] = [:]
    func remap(_ instances: [GPUInstance]) -> [GPUInstance] {
      var updated = instances
      for (index, instance) in instances.enumerated() {
        guard instance.params.y == PrimitiveKind.glyph.shaderValue, instance.radii.w > 0,
          let source = Int(exactly: instance.border.x), source >= stablePrefixCount,
          installed.records.indices.contains(source)
        else { continue }
        let destination: Int
        if let mapped = indices[source] {
          destination = mapped
        } else {
          destination = result.records.count
          result.records.append(installed.records[source])
          indices[source] = destination
        }
        updated[index].border.x = Float(destination)
      }
      return updated
    }

    // Pruning retains child and mask payloads even when only the parent has an exit curve.
    for id in payloadsByID.keys where !committedNodeIDs.contains(id) {
      guard var payload = payloadsByID[id] else { continue }
      if !payload.sharedTextInstances.isEmpty {
        payload.textInstances = remap(payload.textInstances)
      }
      if var transition = payload.textTransition {
        transition.staticInstances = remap(transition.staticInstances)
        transition.outgoingInstances = remap(transition.outgoingInstances)
        transition.incomingInstances = remap(transition.incomingInstances)
        payload.textTransition = transition
      }
      if !payload.canvasTextInstances.isEmpty {
        payload.canvasTextInstances = payload.canvasTextInstances.mapValues(remap)
      }
      if !payload.clipShapeTextInstances.isEmpty {
        payload.clipShapeTextInstances = payload.clipShapeTextInstances.mapValues(remap)
      }
      payloadsByID.updateValue(payload)
    }
    return result.records.isEmpty ? nil : result
  }

  private func reconcileLoopAttachments(
    _ attachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    isIncremental: Bool,
    updatedNodeIDs: [NodeID],
    removedNodeIDs: [NodeID],
    at timestamp: Double,
    motionScene: inout MotionScene
  ) {
    if attachments.isEmpty && activeLoopNodeIDs.isEmpty { return }
    var seen: Set<MotionNodeID> = []
    seen.reserveCapacity(attachments.count)
    for item in attachments {
      seen.insert(item.nodeID)
      motionScene.setLoops(item.specs, for: item.nodeID, at: timestamp)
      activeLoopNodeIDs.insert(item.nodeID)
    }
    if !isIncremental {
      let stale = activeLoopNodeIDs.filter { !seen.contains($0) }
      for id in stale {
        motionScene.setLoops([], for: id, at: timestamp)
        activeLoopNodeIDs.remove(id)
      }
    } else if !activeLoopNodeIDs.isEmpty {
      for id in updatedNodeIDs {
        let mid = id.motionID
        if activeLoopNodeIDs.contains(mid) && !seen.contains(mid) {
          motionScene.setLoops([], for: mid, at: timestamp)
          activeLoopNodeIDs.remove(mid)
        }
      }
      for id in removedNodeIDs {
        let mid = id.motionID
        if activeLoopNodeIDs.contains(mid) && !seen.contains(mid) {
          motionScene.setLoops([], for: mid, at: timestamp)
          activeLoopNodeIDs.remove(mid)
        }
      }
    }
  }
}
