import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

/// `@RenderActor`-owned scene instance encoder owning `UniqueArray<GPUInstance>`, traversal
/// scratch arenas, and specialized gradient/effect emitters for zero steady-frame allocations.
@RenderActor
internal final class SceneEncoder {
  private static let maxEmitDepth = 256

  internal let chrome = FrontChromePass()
  internal var instanceBuffer = UniqueArray<GPUInstance>(capacity: 128)
  internal let gradientEmitter = GradientEmitter()
  internal let effectEmitter = EffectEmitter()

  internal var emitStackScratch: [EmitFrame] = []
  internal var activePathScratch: Set<NodeID> = []
  private var scrollOriginsScratch: [(id: NodeID, originY: Float)] = []
  private var deferredScreenTravelScratch: [DeferredScreenTravelEntry] = []

  internal var effects: EffectFrame { effectEmitter.effects }
  internal var animatingInlineText = false
  internal var hasCaret = false
  internal var caretVisible = true
  internal var hasAnimatedEffects: Bool { animatingInlineText || effectEmitter.hasAnimatedEffects }

  /// Both entering and leaving the last presented glass region change its reflection.
  internal func setPointerPosition(_ position: SIMD2<Float>?, pressed: Bool) -> Bool {
    let previous = effectEmitter.activePointerPositionPt
    let wasPressed = effectEmitter.isPointerPressed
    effectEmitter.setPointerPosition(position)
    let current = effectEmitter.activePointerPositionPt
    effectEmitter.isPointerPressed = current != nil && pressed
    guard previous != current || wasPressed != effectEmitter.isPointerPressed else { return false }
    return effectEmitter.hasInteractiveGlass(at: previous)
      || effectEmitter.hasInteractiveGlass(at: current)
  }

  internal func encode(
    sceneTree: RetainedSceneTree,
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator,
    viewport: SIMD2<Float>,
    scale: Float,
    timestamp: Double,
    recordTrace: Bool,
    hits: inout [HitEntry],
    traceNodes: inout [PresentedNode]
  ) {
    instanceBuffer.removeAll()
    chrome.begin()
    effectEmitter.beginFrame()
    animatingInlineText = false
    hasCaret = false
    let totalNodes = sceneTree.committedNodeIDs.count + sceneTree.exitingNodeIDs.count
    hits.reserveCapacity(totalNodes)
    if recordTrace { traceNodes.reserveCapacity(totalNodes) }

    let (exitingByParent, exitingRoots) = sceneTree.partitionExitingNodes()
    let rootContext = EmitContext(
      inheritedOffset: .zero,
      ancestorExitDelta: .zero,
      clipPt: LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y),
      clipFade: .none,
      inheritedOpacity: 1.0,
      inExitingSubtree: false,
      allowsHitTesting: true,
      isVisuallyHidden: false
    )
    activePathScratch.removeAll(keepingCapacity: true)
    scrollOriginsScratch.removeAll(keepingCapacity: true)
    deferredScreenTravelScratch.removeAll(keepingCapacity: true)
    var state = EncodeState(
      exitingByParent: exitingByParent,
      recordTrace: recordTrace,
      scale: scale,
      timestamp: timestamp,
      reducedMotion: motionScene.reducedMotion,
      hits: [],
      traceNodes: []
    )
    swap(&state.activePath, &activePathScratch)
    swap(&state.scrollOrigins, &scrollOriginsScratch)
    swap(&state.deferredScreenTravel, &deferredScreenTravelScratch)
    swap(&state.hits, &hits)
    swap(&state.traceNodes, &traceNodes)
    defer {
      state.activePath.removeAll(keepingCapacity: true)
      state.scrollOrigins.removeAll(keepingCapacity: true)
      state.deferredScreenTravel.removeAll(keepingCapacity: true)
      swap(&state.activePath, &activePathScratch)
      swap(&state.scrollOrigins, &scrollOriginsScratch)
      swap(&state.deferredScreenTravel, &deferredScreenTravelScratch)
      appendChrome(state: &state)
      swap(&state.hits, &hits)
      swap(&state.traceNodes, &traceNodes)
    }
    if let rootID = sceneTree.rootNodeID {
      emitSubtree(
        nodeID: rootID, context: rootContext, depth: 0,
        sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
      )
    }
    for exitingRootID in exitingRoots {
      emitSubtree(
        nodeID: exitingRootID, context: rootContext, depth: 0,
        sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
      )
    }
    if !state.deferredScreenTravel.isEmpty {
      emitDeferredScreenTravelNodes(
        rootClip: rootContext.clipPt,
        sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
      )
    }
  }

  private func emitSubtree(
    nodeID: NodeID,
    context: EmitContext,
    depth: Int,
    sceneTree: RetainedSceneTree,
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) {
    guard
      let rootFrame = enterEmitFrame(
        nodeID: nodeID, context: context, depth: depth,
        sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
      )
    else {
      return
    }
    emitStackScratch.removeAll(keepingCapacity: true)
    defer { emitStackScratch.removeAll(keepingCapacity: true) }
    emitStackScratch.append(rootFrame)
    while !emitStackScratch.isEmpty {
      let topIdx = emitStackScratch.count - 1
      if emitStackScratch[topIdx].maskStage == 0 {
        if emitStackScratch[topIdx].nextChildIndex < emitStackScratch[topIdx].childIDs.count {
          let idx = emitStackScratch[topIdx].nextChildIndex
          emitStackScratch[topIdx].nextChildIndex = idx + 1
          let childID = emitStackScratch[topIdx].childIDs[idx]
          let childCtx = emitStackScratch[topIdx].childContext
          let nextDepth = emitStackScratch[topIdx].depth + 1
          if let frame = enterEmitFrame(
            nodeID: childID, context: childCtx, depth: nextDepth,
            sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
          ) {
            emitStackScratch.append(frame)
          }
          continue
        }
        transitionEmitFrameToMaskStage(
          &emitStackScratch[topIdx], sceneTree: sceneTree, scroll: scroll, state: &state
        )
      } else if emitStackScratch[topIdx].nextMaskIndex
        < emitStackScratch[topIdx].payload.maskChildIDs.count
      {
        let idx = emitStackScratch[topIdx].nextMaskIndex
        emitStackScratch[topIdx].nextMaskIndex = idx + 1
        let maskID = emitStackScratch[topIdx].payload.maskChildIDs[idx]
        let maskCtx = emitStackScratch[topIdx].maskContext
        let nextDepth = emitStackScratch[topIdx].depth + 1
        if let maskCtx,
          let frame = enterEmitFrame(
            nodeID: maskID, context: maskCtx, depth: nextDepth,
            sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
          )
        {
          emitStackScratch.append(frame)
        }
      } else {
        let finished = emitStackScratch.removeLast()
        emitDeferredFocusRingAndFinish(
          finished, sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
        )
        if chrome.activeRoot != nil { finishChrome(node: finished.payload.nodeID, state: &state) }
      }
    }
  }

  private func enterEmitFrame(
    nodeID: NodeID,
    context: EmitContext,
    depth: Int,
    sceneTree: RetainedSceneTree,
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) -> EmitFrame? {
    guard depth < Self.maxEmitDepth,
      var payload = sceneTree.payloadsByID[nodeID],
      !(context.isVisuallyHidden || payload.visual.isVisuallyHidden),
      let (presented, fromMotionScene) = sceneTree.resolvePresented(
        for: payload, inExitingSubtree: context.inExitingSubtree,
        motionScene: motionScene, hasScrollContainers: !scroll.isEmpty
      ),
      !state.activePath.contains(nodeID)
    else {
      return nil
    }
    if presented.isScreenSpaceTraveling && !context.isDeferredScreenTravel {
      enqueueDeferredScreenTravel(nodeID: nodeID, context: context, state: &state)
      return nil
    }
    let ownOffset = Self.resolvedOwnOffset(visual: payload.visual, presented: presented)
    let (rect, stickyDeltaY) = resolveSubtreeRect(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      context: context, ownOffset: ownOffset, scrollOrigins: state.scrollOrigins,
      scroll: scroll, sceneTree: sceneTree
    )
    let effectiveContext = SceneClipResolver.applyRevealClipIfNeeded(
      presented: presented, rect: rect, context: context, scale: state.scale
    )
    if state.recordTrace && fromMotionScene {
      var traced = presented
      traced.rect = rect
      state.traceNodes.append(traced)
    }
    let transformInfo = Self.resolveNodeTransform(
      visual: payload.visual, presented: presented, rect: rect, context: effectiveContext
    )
    let opacity = Self.combinedOpacity(
      for: payload.visual, presented: presented, inherited: effectiveContext.inheritedOpacity
    )
    let isNodeExiting = effectiveContext.inExitingSubtree || presented.phase == .exiting
    let effectiveAllowsHitTesting =
      effectiveContext.allowsHitTesting && payload.visual.allowsHitTesting
    let canPaint = opacity > 0.001 || payload.visual.blendMode == .destinationIn
    let isEnteringInteractive =
      !isNodeExiting && (presented.phase == .entering || effectiveContext.inEnteringSubtree)
      && payload.visual.opacity > 0.001 && effectiveAllowsHitTesting
    guard !transformInfo.isDegenerate,
      canPaint || (!isNodeExiting && effectiveAllowsHitTesting)
    else {
      return nil
    }
    if payload.visual.isFrontChrome {
      startChrome(node: nodeID, transform: transformInfo, state: &state)
    }
    payload.sampleCanvas(progress: presented.contentTransitionProgress)
    let frame = emitAndBuildFrame(
      nodeID: nodeID, payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      rect: rect, stickyDeltaY: stickyDeltaY, ownOffset: ownOffset, context: effectiveContext,
      transformInfo: transformInfo, opacity: opacity, canPaint: canPaint,
      isNodeExiting: isNodeExiting, allowsHitTesting: effectiveAllowsHitTesting,
      isEnteringInteractive: isEnteringInteractive, depth: depth,
      sceneTree: sceneTree, scroll: scroll, state: &state
    )
    if frame == nil, chrome.activeRoot != nil { finishChrome(node: nodeID, state: &state) }
    return frame
  }

  private func emitAndBuildFrame(
    nodeID: NodeID,
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    rect: LayoutRect,
    stickyDeltaY: Float,
    ownOffset: SIMD2<Float>,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    opacity: Float,
    canPaint: Bool,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    isEnteringInteractive: Bool,
    depth: Int,
    sceneTree: RetainedSceneTree,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) -> EmitFrame? {
    let hasExitingChildren =
      !state.exitingByParent.isEmpty && !(state.exitingByParent[nodeID]?.isEmpty ?? true)
    let hasChildren = !payload.childIDs.isEmpty || hasExitingChildren
    let hasMasks = !payload.maskChildIDs.isEmpty
    var layerIndex = 0
    let (openedLayer, clipState, drawOpacity): (Bool, NodeClipState, Float)
    let fade = sceneTree.glass.contentFade(for: nodeID, presentation: presented)
    if canPaint {
      (openedLayer, clipState, drawOpacity) = emitSelfAndRecordHit(
        payload: payload, presented: presented, rect: rect, hasChildren: hasChildren,
        resolvedGlass: fade != nil,
        context: context, transformInfo: transformInfo, opacity: opacity, layerIndex: &layerIndex,
        isNodeExiting: isNodeExiting, allowsHitTesting: allowsHitTesting, state: &state
      )
    } else if let hitClip = emitHitOnlySelf(
      payload: payload, rect: rect, borderWidth: Float(presented.borderWidth),
      context: context, transformInfo: transformInfo,
      isEnteringInteractive: isEnteringInteractive, hits: &state.hits
    ) {
      (openedLayer, clipState, drawOpacity) = (false, hitClip, 0.0)
    } else {
      return nil
    }
    let isScrollContainer = !scroll.isEmpty && scroll.contains(nodeID)
    if !hasChildren && !hasMasks && !openedLayer && !isScrollContainer {
      return nil
    }
    var frame = buildEmitFrame(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene, rect: rect,
      stickyDeltaY: stickyDeltaY, ownOffset: ownOffset, context: context,
      transformInfo: transformInfo, clipState: clipState, drawOpacity: drawOpacity * (fade ?? 1),
      canPaint: canPaint, isNodeExiting: isNodeExiting,
      allowsHitTesting: allowsHitTesting, openedLayer: openedLayer,
      isScrollContainer: isScrollContainer, depth: depth,
      sceneTree: sceneTree, scroll: scroll, state: &state
    )
    frame.layerIndex = layerIndex
    return frame
  }
}

extension SceneEncoder {
  private func emitSelfAndRecordHit(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    hasChildren: Bool,
    resolvedGlass: Bool,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    opacity: Float,
    layerIndex: inout Int,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    state: inout EncodeState
  ) -> (openedLayer: Bool, clipState: NodeClipState, drawOpacity: Float) {
    let scale = state.scale
    let rectPx = SceneClipResolver.scaledRect(rect, scale: scale)
    let radiiPx = Self.resolvedRadiiPx(visual: payload.visual, presented: presented, scale: scale)
    let selfStartIdx = instanceBuffer.count
    let clipPx = SceneClipResolver.scaledClip(context.clipPt, scale: scale)
    let clipFade = context.clipFade.packed(for: clipPx)
    let collected =
      chrome.activeRoot != nil
      && collectChrome(
        payload: payload, rect: rect, context: context, transform: transformInfo,
        radius: abs(radiiPx.x) / scale,
        opacity: opacity, allowsHitTesting: allowsHitTesting && !isNodeExiting,
        blur: Double(presented.backdropBlur)
      )
    let effect = payload.visual.effectSpec
    let needsBackdrop = effect?.kind == .liquidGlass || effect?.phase == .backdrop
    if !collected && !needsBackdrop {
      emitBackdropBlurIfNeeded(
        presented: presented, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, scale: scale
      )
    }
    let content = NodeContentClip(
      payload: payload, rect: rect, borderWidth: Float(presented.borderWidth)
    )
    let contentRadiiPx = content.radiiPx(radiiPx, scale: scale)
    let needsClipLayer = SceneClipResolver.needsNestedClipLayer(
      visual: payload.visual, content: content, radiiPx: contentRadiiPx,
      parentClipPx: clipPx, context: context, scale: scale
    )
    let shadow = Self.nodeShadow(
      payload: payload, presented: presented, rectPx: rectPx, radiiPx: radiiPx, scale: scale)
    layerIndex = instanceBuffer.count
    let openedLayer = beginLayerIfNeeded(
      payload: payload, presented: presented, hasChildren: hasChildren,
      shadow: shadow, needsClipLayer: needsClipLayer, transformInfo: transformInfo,
      rectPx: rectPx, clipPx: clipPx, clipFade: clipFade, opacity: opacity, scale: scale
    )
    let drawOpacity: Float = openedLayer ? 1.0 : opacity
    if !collected && needsBackdrop {
      effectEmitter.emitIfNeeded(
        visual: payload.visual, presented: presented, rect: rect, rectPx: rectPx,
        radiiPx: radiiPx, clipPx: openedLayer ? GPUInstance.noClip : clipPx,
        clipFade: openedLayer ? .zero : clipFade, opacity: drawOpacity,
        scale: scale, timestamp: state.timestamp, context: context,
        beforeBackground: true, samplesParentBackdrop: openedLayer,
        interactiveTransform: transformInfo.worldTransform, reducedMotion: state.reducedMotion,
        resolvedGlass: resolvedGlass, into: &instanceBuffer
      )
    }
    let clipState = SceneClipResolver.resolveNodeClipState(
      visual: payload.visual, content: content, radiiPx: contentRadiiPx,
      openedLayer: openedLayer, hasTransform: transformInfo.hasTransform,
      context: context, scale: scale
    )
    let hasMasks =
      !payload.visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    emitNodeVisuals(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
      shadow: shadow, clipState: clipState, openedLayer: openedLayer, opacity: drawOpacity,
      context: context, deferFocusRing: hasChildren || hasMasks, state: state
    )
    if !isNodeExiting && allowsHitTesting {
      let hitClipPt =
        transformInfo.hasTransform ? RetainedSceneTree.unclippedLayoutRect : context.clipPt
      Self.recordHit(
        payload: payload, rect: rect, clipPt: hitClipPt,
        transform: transformInfo.worldTransform, ancestorClips: transformInfo.ancestorClips,
        instanceRange: selfStartIdx..<instanceBuffer.count, into: &state.hits
      )
    }
    return (openedLayer, clipState, drawOpacity)
  }

  private func buildEmitFrame(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    rect: LayoutRect,
    stickyDeltaY: Float,
    ownOffset: SIMD2<Float>,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    clipState: NodeClipState,
    drawOpacity: Float,
    canPaint: Bool,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    openedLayer: Bool,
    isScrollContainer: Bool,
    depth: Int,
    sceneTree: RetainedSceneTree,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) -> EmitFrame {
    let nodeID = payload.nodeID
    state.activePath.insert(nodeID)
    let combinedOwnOffset = SIMD2(ownOffset.x, ownOffset.y + stickyDeltaY)
    let nextLayerScopeID: UInt64
    if openedLayer {
      state.nextLayerScopeID &+= 1
      nextLayerScopeID = state.nextLayerScopeID
    } else {
      nextLayerScopeID = context.layerScopeID
    }
    let childContext = Self.makeChildContext(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      parentContext: context, transformInfo: transformInfo, ownOffset: combinedOwnOffset,
      clipState: clipState, drawOpacity: drawOpacity, layerScopeID: nextLayerScopeID,
      isNodeExiting: isNodeExiting, allowsHitTesting: allowsHitTesting, scroll: scroll
    )
    if isScrollContainer { state.scrollOrigins.append((id: nodeID, originY: rect.y)) }
    let exitingChildren = state.exitingByParent[payload.nodeID]
    let childIDs: [NodeID]
    if let ordered = sceneTree.orderedChildIDs(for: payload, exitingChildren: exitingChildren) {
      childIDs = ordered
    } else if let exitingChildren, !exitingChildren.isEmpty {
      childIDs = payload.childIDs + exitingChildren
    } else {
      childIDs = payload.childIDs
    }
    return EmitFrame(
      payload: payload, rect: rect, parentContext: context, childContext: childContext,
      transformInfo: transformInfo, ownOffset: combinedOwnOffset, clipState: clipState,
      drawOpacity: drawOpacity, canPaint: canPaint, isNodeExiting: isNodeExiting,
      openedLayer: openedLayer, pushedScrollOrigin: isScrollContainer, depth: depth,
      childIDs: childIDs
    )
  }

  private func enqueueDeferredScreenTravel(
    nodeID: NodeID,
    context: EmitContext,
    state: inout EncodeState
  ) {
    var visualTransforms: [DeferredAncestorTransform] = []
    if !context.transform.isIdentity {
      for frame in emitStackScratch where frame.transformInfo.hasTransform {
        visualTransforms.append(
          DeferredAncestorTransform(
            rect: frame.rect,
            scale: frame.transformInfo.scale,
            scalePivotPt: frame.transformInfo.scalePivotPt,
            rotation: frame.transformInfo.rotation,
            rotationPivotPt: frame.transformInfo.rotationPivotPt
          )
        )
      }
    }
    state.deferredScreenTravel.append(
      DeferredScreenTravelEntry(
        nodeID: nodeID,
        inheritedOffset: context.inheritedOffset,
        ancestorExitDelta: context.ancestorExitDelta,
        inheritedOpacity: context.inheritedOpacity,
        inEnteringSubtree: context.inEnteringSubtree,
        inExitingSubtree: context.inExitingSubtree,
        allowsHitTesting: context.allowsHitTesting,
        transform: context.transform,
        ancestorVisualTransforms: visualTransforms
      )
    )
  }

  private func emitDeferredScreenTravelNodes(
    rootClip: LayoutRect,
    sceneTree: RetainedSceneTree,
    motionScene: borrowing MotionScene,
    scroll: ScrollCoordinator,
    state: inout EncodeState
  ) {
    let pendingTravel = state.deferredScreenTravel
    state.deferredScreenTravel.removeAll(keepingCapacity: true)
    let scale = state.scale
    for entry in pendingTravel {
      let start = instanceBuffer.count
      for layer in entry.ancestorVisualTransforms {
        instanceBuffer.append(
          GPUInstance.layerBegin(
            rect: SceneClipResolver.scaledRect(layer.rect, scale: scale),
            opacity: 1.0, blurSigma: 0.0, blendMode: .normal,
            rotation: layer.rotation, pivot: layer.rotationPivotPt * scale,
            scale: layer.scale, scalePivot: layer.scalePivotPt * scale,
            clip: GPUInstance.noClip, fade: .zero
          )
        )
      }
      chrome.travelLayers = start..<instanceBuffer.count
      let travelCtx = EmitContext(
        inheritedOffset: entry.inheritedOffset,
        ancestorExitDelta: entry.ancestorExitDelta,
        clipPt: rootClip, clipFade: .none,
        inheritedOpacity: entry.inheritedOpacity,
        inEnteringSubtree: entry.inEnteringSubtree,
        inExitingSubtree: entry.inExitingSubtree,
        allowsHitTesting: entry.allowsHitTesting,
        isVisuallyHidden: false,
        transform: entry.transform,
        ancestorClips: [],
        isDeferredScreenTravel: true
      )
      emitSubtree(
        nodeID: entry.nodeID, context: travelCtx, depth: 0,
        sceneTree: sceneTree, motionScene: motionScene, scroll: scroll, state: &state
      )
      chrome.travelLayers = 0..<0
      for _ in entry.ancestorVisualTransforms {
        instanceBuffer.append(GPUInstance.layerEnd())
      }
    }
  }
}
