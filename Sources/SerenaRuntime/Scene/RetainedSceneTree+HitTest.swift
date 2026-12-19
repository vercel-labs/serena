import SerenaCore
import SerenaLayout
import SerenaRender

extension RetainedSceneTree {
  internal func rebuildCommittedHitEntriesIfNeeded(
    viewport: SIMD2<Float>, scroll: ScrollCoordinator
  ) {
    guard hitEntriesNeedRebuild else { return }
    hitEntriesNeedRebuild = false
    latestHitEntries.removeAll(keepingCapacity: true)
    guard let rootID = rootNodeID else { return }
    let viewportClip = LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y)
    var visited: Set<NodeID> = []
    var scrollOrigins: [(id: NodeID, originY: Float)] = []
    var stack: [(id: NodeID, context: SubtreeCollectContext)] = [
      (rootID, .root(clip: viewportClip))
    ]
    while let current = stack.popLast() {
      guard visited.insert(current.id).inserted,
        let payload = payloadsByID[current.id]
      else {
        continue
      }
      let resolved = resolveHitContext(
        for: payload, context: current.context, scroll: scroll, scrollOrigins: scrollOrigins
      )
      if resolved.emitHit {
        latestHitEntries.append(
          HitEntry(
            nodeID: payload.nodeID,
            key: payload.key,
            role: payload.role,
            label: payload.label,
            rect: resolved.hitRect,
            clipRect: resolved.hitClip,
            instanceRange: 0..<0,
            provenance: payload.provenance,
            transform: resolved.hitTransform,
            ancestorClips: resolved.hitAncestorClips,
            isSticky: payload.visual.stickyPin != nil
          )
        )
      }
      if !payload.maskChildIDs.isEmpty {
        var maskCtx = resolved.childContext
        maskCtx.allowsHitTesting = false
        maskCtx.inheritedOpacity = 1.0
        for maskID in payload.maskChildIDs.reversed() {
          stack.append((maskID, maskCtx))
        }
      }
      // A virtual slice can remount while a scroll is in flight. Until paint, pick in the
      // same residual coordinate space and stacking order as the scene encoder.
      var children = payload.childIDs
      var childContext = resolved.childContext
      if payload.scrollSpec != nil {
        scrollOrigins.append((id: current.id, originY: resolved.hitRect.y))
        childContext.inheritedOffset -= scroll.childScrollOffset(for: current.id)
        children = orderedChildIDs(for: payload, exitingChildren: nil) ?? children
      }
      for childID in children.reversed() {
        stack.append((childID, childContext))
      }
    }
  }

  private func resolveHitContext(
    for payload: PresentedNodePayload,
    context: SubtreeCollectContext,
    scroll: ScrollCoordinator,
    scrollOrigins: [(id: NodeID, originY: Float)]
  ) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: SubtreeCollectContext
  ) {
    let visual = payload.visual
    let absRect = payload.layoutRect
    let rawOffset = context.inheritedOffset + visual.combinedOffset
    var effectiveOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0,
      rawOffset.y.isFinite ? rawOffset.y : 0
    )
    let effectiveHidden = context.isVisuallyHidden || visual.isVisuallyHidden
    let effectiveAllowsHit = context.allowsHitTesting && visual.allowsHitTesting
    let baseOpacity: Float = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let liveOpacity: Float =
      visual.liveOpacity.map { l in
        let v = l.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    let effectiveOpacity = context.inheritedOpacity * min(max(baseOpacity * liveOpacity, 0.0), 1.0)
    let hx = absRect.x + effectiveOffset.x
    let hy = absRect.y + effectiveOffset.y
    var hitRect = LayoutRect(
      x: hx.isFinite ? hx : absRect.x,
      y: hy.isFinite ? hy : absRect.y,
      width: absRect.width,
      height: absRect.height
    )
    if let pinnedY = scroll.resolveStickyY(
      for: payload, rect: hitRect, scrollOrigins: scrollOrigins, sceneTree: self
    ) {
      hitRect.y = pinnedY
      effectiveOffset.y = pinnedY - absRect.y
    }
    let scaleVec = visual.scale
    let isDegenerate = abs(scaleVec.x) <= 1e-5 || abs(scaleVec.y) <= 1e-5
    let scalePivot = SIMD2<Float>(
      hitRect.x + visual.scaleAnchor.x * hitRect.width,
      hitRect.y + visual.scaleAnchor.y * hitRect.height
    )
    let rotPivot = SIMD2<Float>(
      hitRect.x + visual.rotationAnchor.x * hitRect.width,
      hitRect.y + visual.rotationAnchor.y * hitRect.height
    )
    let localTransform = HitTransform.nodeTransform(
      scale: scaleVec, scalePivot: scalePivot,
      rotation: visual.rotationRadians, rotationPivot: rotPivot
    )
    let hasTransform = !localTransform.isIdentity
    let nodeTransform = context.transform.concatenating(localTransform)
    let nodeAncestorClips: [HitClip] =
      hasTransform
      ? (context.ancestorClips
        + [HitClip(rect: context.inheritedClip, transform: context.transform)])
      : context.ancestorClips
    let hitClip = hasTransform ? Self.unclippedLayoutRect : context.inheritedClip
    let emitHit =
      !context.hiddenByDisplayNone && !effectiveHidden && !isDegenerate && effectiveAllowsHit
      && !visual.hitTestChildrenOnly
      && (effectiveOpacity > 0.001 || visual.contentShapeRect)
    let content = NodeContentClip(payload: payload, rect: hitRect, borderWidth: visual.borderWidth)
    let childContext = SubtreeCollectContext(
      inheritedClip: content.intersecting(hitClip),
      inheritedOffset: effectiveOffset,
      inheritedOpacity: effectiveOpacity,
      hiddenByDisplayNone: context.hiddenByDisplayNone || isDegenerate,
      isVisuallyHidden: effectiveHidden,
      allowsHitTesting: effectiveAllowsHit,
      transform: nodeTransform,
      ancestorClips: nodeAncestorClips
    )
    return (hitRect, hitClip, nodeTransform, nodeAncestorClips, emitHit, childContext)
  }
}

extension RenderPipeline {
  /// A field's independently panned text leaf may not be under the pointer. Snapshot its
  /// presentation with the pick so a render-only frame cannot change the coordinate space.
  package func pickPointer(
    at point: SIMD2<Float>, lastPosition: SIMD2<Float>?, pressed: Bool, includePresentation: Bool
  ) -> (PickResult, [HitEntry], needsPresent: Bool, hasVisibleIndicators: Bool) {
    let redraw = setPointerPosition(lastPosition, pressed: pressed)
    let result = pick(at: point)
    // Skip a second actor hop for pointer movement over an idle scroll view.
    let indicators =
      !scroll.isEmpty
      && result.hits.contains {
        scroll.scrollBarOverlayState(for: $0.nodeID) != nil
      }
    return (result, includePresentation ? hitEntries : [], redraw, indicators)
  }
}
