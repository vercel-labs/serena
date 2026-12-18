import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

extension AppSession {
  // MARK: - Layout Slot & Custom Container Bookkeeping

  internal func nodeID(forLayoutID layoutID: LayoutNodeID) -> NodeID? {
    let idx = Int(layoutID.rawValue)
    guard idx >= 0 && idx < nodeIDByLayoutSlot.count else { return nil }
    return nodeIDByLayoutSlot[idx]
  }

  private func setLayoutSlotMeta(
    layoutID: LayoutNodeID,
    nodeID: NodeID,
    meta: SnapshotNodeMeta
  ) {
    let idx = Int(layoutID.rawValue)
    if idx >= nodeIDByLayoutSlot.count {
      let growTo = idx + 1
      nodeIDByLayoutSlot.append(
        contentsOf: repeatElement(nil, count: growTo - nodeIDByLayoutSlot.count)
      )
      snapshotMetaByLayoutSlot.append(
        contentsOf: repeatElement(nil, count: growTo - snapshotMetaByLayoutSlot.count)
      )
    }
    nodeIDByLayoutSlot[idx] = nodeID
    snapshotMetaByLayoutSlot[idx] = meta
  }

  private func clearLayoutSlotMeta(layoutID: LayoutNodeID) {
    let idx = Int(layoutID.rawValue)
    if idx >= 0 && idx < nodeIDByLayoutSlot.count {
      nodeIDByLayoutSlot[idx] = nil
      snapshotMetaByLayoutSlot[idx] = nil
    }
  }

  private func reconcileCustomLayout(
    _ nextBox: CustomLayoutBox?,
    nodeID: NodeID,
    layoutID: LayoutNodeID,
    layoutStore: inout LayoutStore
  ) {
    if let nextBox {
      let prev = customLayoutByLayoutID[layoutID]
      customLayoutByLayoutID[layoutID] = nextBox
      let unchanged = prev != nil && nextBox.cacheKey != 0 && prev?.cacheKey == nextBox.cacheKey
      if !unchanged { layoutStore.markDirty(layoutID) }
    } else if customLayoutByLayoutID.removeValue(forKey: layoutID) != nil {
      hiddenCustomChildNodeIDsByContainer.removeValue(forKey: nodeID)
      layoutStore.markDirty(layoutID)
    }
  }

  internal func rebuildAllHiddenCustomNodeIDs() {
    if hiddenCustomChildNodeIDsByContainer.isEmpty {
      if !allHiddenCustomDirectNodeIDs.isEmpty {
        allHiddenCustomDirectNodeIDs.removeAll(keepingCapacity: true)
        hiddenCustomEpoch &+= 1
      }
      return
    }
    scratchHiddenCustomNodeIDs.removeAll(keepingCapacity: true)
    for hiddenSet in hiddenCustomChildNodeIDsByContainer.values {
      for id in hiddenSet { scratchHiddenCustomNodeIDs.insert(id) }
    }
    if scratchHiddenCustomNodeIDs != allHiddenCustomDirectNodeIDs {
      swap(&allHiddenCustomDirectNodeIDs, &scratchHiddenCustomNodeIDs)
      hiddenCustomEpoch &+= 1
    }
  }

  private func reconcileMaskWrapper(
    for nodeID: NodeID,
    maskLayoutIDs: [LayoutNodeID],
    layoutStore: inout LayoutStore
  ) -> LayoutNodeID? {
    guard !maskLayoutIDs.isEmpty else {
      if let wrapperID = maskWrapperLayoutIDByNodeID.removeValue(forKey: nodeID) {
        layoutStore.removeNode(wrapperID)
      }
      return nil
    }
    let wrapperStyle = CompactStyle(
      display: .flex, direction: .column, position: .absolute,
      insets: PositionInsets(top: 0, right: 0, bottom: 0, left: 0)
    )
    let wrapperID: LayoutNodeID
    if let existing = maskWrapperLayoutIDByNodeID[nodeID] {
      wrapperID = existing
      layoutStore.setStyle(wrapperStyle, for: wrapperID)
    } else {
      wrapperID = layoutStore.addNode(style: wrapperStyle)
      maskWrapperLayoutIDByNodeID[nodeID] = wrapperID
    }
    layoutStore.setChildren(maskLayoutIDs, for: wrapperID)
    return wrapperID
  }

  private func reconcileSingleDescriptor(
    _ node: NodeDescriptor,
    layoutStore: inout LayoutStore
  ) -> LayoutNodeID {
    let layoutID: LayoutNodeID
    if let existing = layoutIDByNodeID[node.id] {
      layoutID = existing
      layoutStore.setStyle(node.style, for: layoutID)
    } else {
      layoutID = layoutStore.addNode(style: node.style)
      layoutIDByNodeID[node.id] = layoutID
    }
    setLayoutSlotMeta(
      layoutID: layoutID, nodeID: node.id,
      meta: SnapshotNodeMeta(
        key: node.key, role: node.role, label: node.label,
        provenance: node.provenance, scrollEnabled: node.scrollEnabled
      )
    )
    reconcileCustomLayout(
      node.customLayout, nodeID: node.id, layoutID: layoutID, layoutStore: &layoutStore
    )
    if !node.gridColumns.isEmpty || !node.gridRows.isEmpty {
      layoutStore.setGridTemplate(columns: node.gridColumns, rows: node.gridRows, for: layoutID)
      gridTemplateNodeIDs.insert(node.id)
    } else if gridTemplateNodeIDs.remove(node.id) != nil {
      layoutStore.setGridTemplate(columns: [], rows: [], for: layoutID)
    }
    textEmitter.reconcileText(
      for: node, layoutID: layoutID, layoutStore: &layoutStore, subtreeCache: subtreeCache
    )
    return layoutID
  }

  private func pruneRemovedNodes(removing staleIDs: [NodeID], layoutStore: inout LayoutStore) {
    guard !staleIDs.isEmpty else { return }
    for nodeID in staleIDs {
      if let wrapperID = maskWrapperLayoutIDByNodeID.removeValue(forKey: nodeID) {
        layoutStore.removeNode(wrapperID)
      }
      let layoutID = layoutIDByNodeID.removeValue(forKey: nodeID)
      if let layoutID {
        clearLayoutSlotMeta(layoutID: layoutID)
        customLayoutByLayoutID.removeValue(forKey: layoutID)
        layoutStore.removeNode(layoutID)
      }
      hiddenCustomChildNodeIDsByContainer.removeValue(forKey: nodeID)
      hiddenCustomNodeIDs.remove(nodeID)
      gridTemplateNodeIDs.remove(nodeID)
      textEmitter.pruneNode(nodeID, layoutID: layoutID)
      matchedGeometry.pruneNode(nodeID)
      subtreeCache.pruneNode(nodeID)
    }
    if !hiddenCustomChildNodeIDsByContainer.isEmpty {
      let staleSet = Set(staleIDs)
      for containerID in Array(hiddenCustomChildNodeIDsByContainer.keys) {
        hiddenCustomChildNodeIDsByContainer[containerID]?.subtract(staleSet)
      }
      rebuildAllHiddenCustomNodeIDs()
    }
  }

  /// Measure a provisional tree without mounting views, producing GPU payloads,
  /// advancing the commit ID or changing the pipeline's retained subtree tokens.
  package func measureProvisionalLayout(root: NodeDescriptor, viewport: SIMD2<Float>) {
    let scratch = SubtreeReconcileCache()
    let result = scratch.reconcileCommitTree(
      root, commitID: commitCount &+ 1, allowSkip: false,
      layoutStore: &layoutStore,
      reconcileDescriptor: { node, store in
        if self.layoutIDByNodeID[node.id] == nil { self.provisionalLayoutIDs.insert(node.id) }
        return self.reconcileSingleDescriptor(node, layoutStore: &store)
      },
      reconcileMaskWrapper: { nodeID, maskIDs, store in
        self.reconcileMaskWrapper(for: nodeID, maskLayoutIDs: maskIDs, layoutStore: &store)
      },
      pruneRemoved: { _, _ in }
    )
    if let id = result.outcome.rootLayoutID {
      computeCommitLayout(rootLayoutID: id, viewport: SceneCommit.sanitizeViewport(viewport))
    }
  }

  internal func reconcileCommitTree(
    _ root: NodeDescriptor,
    commitID: UInt64,
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil
  ) -> ReconcileOutcome {
    let result = subtreeCache.reconcileCommitTree(
      root,
      commitID: commitID,
      speculativeNodeIDs: provisionalLayoutIDs,
      expandSkippedSubtree: expandSkippedSubtree,
      layoutStore: &layoutStore,
      reconcileDescriptor: { node, store in
        self.reconcileSingleDescriptor(node, layoutStore: &store)
      },
      reconcileMaskWrapper: { nodeID, maskIDs, store in
        self.reconcileMaskWrapper(for: nodeID, maskLayoutIDs: maskIDs, layoutStore: &store)
      },
      pruneRemoved: { staleIDs, store in
        self.pruneRemovedNodes(removing: staleIDs, layoutStore: &store)
      }
    )
    provisionalLayoutIDs.removeAll(keepingCapacity: true)
    lastLifecycleDiff = result.lifecycleDiff
    return result.outcome
  }

}

extension AppSession {
  // MARK: - Visible Payload Assembly & Tree Snapshot

  internal func appendVisibleNode(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> Int {
    let payloadIndex = builder.nodes.count
    var effectiveOffset = matchedGeometry.resolvedOffset(for: node.id) ?? node.visual.offset
    var node = node
    if !node.editingSelections.isEmpty {
      effectiveOffset.x += resolveEditingSelection(for: &node, parentID: parentID, rect: absRect)
    } else if textEmitter.horizontalReveal?.leaf == node.id {
      textEmitter.horizontalReveal = nil
    }
    let (payload, textTransitionGen) = buildPresentedPayload(
      node: node, parentID: parentID, absRect: absRect, effectiveOffset: effectiveOffset,
      payloadIndex: payloadIndex, scale: scale, into: &builder
    )
    builder.targets.append(
      makeMotionTarget(
        for: node, rect: absRect, effectiveOffset: effectiveOffset,
        textTransitionGen: textTransitionGen
      )
    )
    if !node.loopSpecs.isEmpty {
      builder.loopAttachments.append((nodeID: node.id.motionID, specs: node.loopSpecs))
    }
    builder.nodes.append(payload)
    return payloadIndex
  }

  private func buildPresentedPayload(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    effectiveOffset: SIMD2<Float>,
    payloadIndex: Int,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> (payload: PresentedNodePayload, textTransitionGen: UInt64) {
    let contentInsetX =
      node.style.layoutDirection.isRTL
      ? (Self.finiteNonNegative(node.style.padding.trailing)
        + Self.finiteNonNegative(node.style.border.trailing))
      : (Self.finiteNonNegative(node.style.padding.leading)
        + Self.finiteNonNegative(node.style.border.leading))
    let contentInset = SIMD2<Float>(
      contentInsetX,
      Self.finiteNonNegative(node.style.padding.top) + Self.finiteNonNegative(node.style.border.top)
    )
    let resolvedImage = node.visual.image.flatMap { image in
      imageManager.stageNodeImage(
        image, payloadIndex: payloadIndex, target: .nodeBackground, into: &builder
      )
    }
    let hasCold = node.visual.hasColdState
    let canvas =
      hasCold
      ? imageManager.stageCanvasPrimitivesMedia(
        node.visual.canvasPrimitives, payloadIndex: payloadIndex, isClipShape: false,
        scale: scale, glyphRenderMode: glyphRenderMode, textEmitter: textEmitter, into: &builder
      ) : (stripped: [], texts: [:], images: [:])
    let clip =
      hasCold
      ? imageManager.stageCanvasPrimitivesMedia(
        node.visual.clipShapePrimitives, payloadIndex: payloadIndex, isClipShape: true,
        scale: scale, glyphRenderMode: glyphRenderMode, textEmitter: textEmitter, into: &builder
      ) : (stripped: [], texts: [:], images: [:])
    var visual = node.visual
    if node.transition != nil, visual.effectSpec?.kind == .liquidGlass {
      visual.effectSpec?.glassTransition = .identity
    }
    if hasCold || effectiveOffset != .zero {
      visual.offset = effectiveOffset
      visual.image = nil
      visual.gradient = visual.gradient?.normalizedForRender()
      visual.canvasPrimitives = canvas.stripped
      visual.clipShapePrimitives = clip.stripped
    }
    if let hl = textEmitter.readOnlySelectionHighlights[node.id], node.text != nil {
      let rects = readOnlySelectionRanges(for: node.id, range: hl.range).flatMap {
        textSelectionRects(nodeID: node.id, range: $0)
      }
      if !rects.isEmpty {
        visual.selectionHighlightRects = rects
        visual.selectionHighlightColor = hl.color
      }
    }
    let textInsts = textEmitter.emitLocalTextInstances(
      for: node, rect: absRect, scale: scale, glyphRenderMode: glyphRenderMode,
      payloadIndex: payloadIndex, subtreeCache: subtreeCache, imageManager: imageManager,
      into: &builder
    )
    let (textTransition, textGen) =
      node.textContentTransition == .none
        && textEmitter.previousTextTransitionByNodeID[node.id] == nil
      ? (nil, UInt64(0))
      : textEmitter.resolveTextContentTransition(
        for: node, rect: absRect, scale: scale, glyphRenderMode: glyphRenderMode,
        commitTimestamp: lastCommitTimestamp, payloadIndex: payloadIndex,
        newInstances: textInsts.instances, imageManager: imageManager, into: &builder
      )
    let payload = PresentedNodePayload(
      nodeID: node.id, parentID: parentID, childIDs: [], maskChildIDs: [],
      key: node.key, role: node.role, label: node.label, layoutRect: absRect,
      contentInsetOrigin: contentInset, visual: visual, resolvedImage: resolvedImage,
      sharedTextInstances: textInsts, textTransition: textTransition,
      textContentTransition: node.textContentTransition,
      canvasTextInstances: canvas.texts, canvasResolvedImages: canvas.images,
      clipShapeTextInstances: clip.texts, clipShapeResolvedImages: clip.images,
      scrollSpec: makeScrollSpec(for: node, rect: absRect), provenance: node.provenance
    )
    return (payload, textGen)
  }

  private func makeMotionTarget(
    for node: NodeDescriptor,
    rect: LayoutRect,
    effectiveOffset: SIMD2<Float>,
    textTransitionGen: UInt64
  ) -> SceneTargetNode {
    let visual = node.visual
    let safeOpacity = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let radii = visual.cornerRadii
    let fgColor: Color =
      node.textContentTransition == .interpolate ? (node.text?.1.color ?? .clear) : .clear
    return SceneTargetNode(
      id: node.id.motionID, rect: rect, opacity: Double(safeOpacity),
      scale: SIMD2(Double(visual.scale.x), Double(visual.scale.y)),
      rotation: Double(visual.rotationRadians),
      offset: SIMD2(Double(effectiveOffset.x), Double(effectiveOffset.y)),
      cornerRadii: SIMD4(Double(radii.x), Double(radii.y), Double(radii.z), Double(radii.w)),
      blur: Double(visual.layerBlurSigma), backdropBlur: Double(visual.backdropBlurSigma),
      fill: visual.background, borderColor: visual.borderColor,
      borderWidth: Double(visual.borderWidth), shadowColor: visual.shadowColor,
      shadowSigma: Double(visual.shadowSigma),
      shadowOffset: SIMD2(Double(visual.shadowOffset.x), Double(visual.shadowOffset.y)),
      foregroundColor: fgColor,
      contentTransitionGeneration: visual.canvasAnimation?.generation ?? textTransitionGen,
      isShapeTransition: visual.canvasAnimation != nil,
      travelMode: node.travelMode,
      transition: node.transition ?? visual.effectSpec?.glassPresence ?? .identity,
      animation: node.motionSpec ?? .instant
    )
  }

  private struct SnapshotFrame {
    let nodeID: NodeID
    let layoutID: LayoutNodeID
    let meta: SnapshotNodeMeta
    let text: String?
    let absRect: LayoutRect
    let childNodeIDs: [NodeID]
    var nextChildIndex: Int = 0
    var childSnapshots: [RuntimeNodeSnapshot] = []
  }

  internal func buildSnapshot(rootID: NodeID) -> RuntimeNodeSnapshot? {
    var seen: Set<NodeID> = []
    guard let rootFrame = enterSnapshotFrame(nodeID: rootID, seen: &seen) else { return nil }
    var stack: [SnapshotFrame] = [rootFrame]
    var rootSnapshot: RuntimeNodeSnapshot?
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].childNodeIDs.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        if let frame = enterSnapshotFrame(nodeID: stack[topIdx].childNodeIDs[idx], seen: &seen) {
          stack.append(frame)
        }
      } else {
        let finished = stack.removeLast()
        let snap = RuntimeNodeSnapshot(
          nodeID: finished.nodeID, layoutNodeID: finished.layoutID, key: finished.meta.key,
          role: finished.meta.role, label: finished.meta.label, text: finished.text,
          rect: finished.absRect, provenance: finished.meta.provenance,
          scrollEnabled: finished.meta.scrollEnabled, children: finished.childSnapshots
        )
        if stack.isEmpty {
          rootSnapshot = snap
        } else {
          stack[stack.count - 1].childSnapshots.append(snap)
        }
      }
    }
    return rootSnapshot
  }

  private func enterSnapshotFrame(
    nodeID: NodeID,
    seen: inout Set<NodeID>
  ) -> SnapshotFrame? {
    guard seen.insert(nodeID).inserted,
      let layoutID = layoutIDByNodeID[nodeID]
    else {
      return nil
    }
    let slotIdx = Int(layoutID.rawValue)
    guard slotIdx >= 0 && slotIdx < snapshotMetaByLayoutSlot.count,
      let meta = snapshotMetaByLayoutSlot[slotIdx]
    else {
      return nil
    }
    let absRect = lastLayoutRect(for: nodeID) ?? .zero
    let text = textEmitter.textByLayoutID[layoutID]?.text
    let maskWrapper = maskWrapperLayoutIDByNodeID[nodeID]
    var childNodeIDs: [NodeID] = []
    layoutStore.forEachChild(of: layoutID) { childLayoutID in
      if let maskWrapper, childLayoutID == maskWrapper { return }
      if let childNodeID = self.nodeID(forLayoutID: childLayoutID) {
        childNodeIDs.append(childNodeID)
      }
    }
    var frame = SnapshotFrame(
      nodeID: nodeID, layoutID: layoutID, meta: meta, text: text,
      absRect: absRect, childNodeIDs: childNodeIDs
    )
    frame.childSnapshots.reserveCapacity(childNodeIDs.count)
    return frame
  }
}
