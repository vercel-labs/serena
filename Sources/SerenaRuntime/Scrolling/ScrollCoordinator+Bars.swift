import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension ScrollCoordinator {
  private nonisolated static let scrollBarTrackMargin: Double = 3.0
  private nonisolated static let scrollBarTrackPad: Double = 4.0
  private nonisolated static let scrollBarMinBaseThumb: Double = 28.0
  private nonisolated static let scrollBarMinScrunchedThumb: Double = 12.0
  private nonisolated static let scrollBarScrollableThreshold: Double = 0.5

  internal func markScrollBarActive(
    _ entry: inout ScrollContainerEntry,
    at timestamp: Double?,
    fallback: Double
  ) -> Bool {
    guard entry.showsIndicators else { return false }
    let bounds = entry.physics.maxOffset
    let scrollableX =
      entry.physics.axisLock != .vertical && bounds.x > Self.scrollBarScrollableThreshold
    let scrollableY =
      entry.physics.axisLock != .horizontal && bounds.y > Self.scrollBarScrollableThreshold
    guard scrollableX || scrollableY else { return false }
    _ = entry.bar.send(.activity(timestamp: timestamp, fallbackTimestamp: fallback))
    return true
  }

  internal func notifyScrollBarSettled(
    _ entry: inout ScrollContainerEntry,
    at timestamp: Double
  ) -> Bool {
    guard !entry.bar.state.isHidden else { return false }
    let stillActive = isContainerActive(entry)
    guard !stillActive else { return false }
    let effects = entry.bar.send(.settled(timestamp: timestamp, isScrollActive: false))
    return !effects.isEmpty || entry.bar.state.needsAnimationTick
  }

  internal func markVirtualScrollSynced(nodeID: NodeID, offset: Double) {
    guard offset.isFinite, var entry = containers[nodeID] else { return }
    entry.lastSyncedVirtualOffset = max(offset, 0.0)
    containers[nodeID] = entry
  }

  internal func virtualScrollSyncSnapshot(
    for nodeIDs: [NodeID]? = nil
  ) -> [VirtualScrollSyncEntry] {
    let targetIDs = nodeIDs ?? Array(containers.keys)
    var result: [VirtualScrollSyncEntry] = []
    result.reserveCapacity(targetIDs.count)
    for nodeID in targetIDs {
      guard let entry = containers[nodeID] else { continue }
      let st = entry.interaction.state
      let gestureNeedsTick = st.needsGestureFrameTick(
        isPhysicsDragging: entry.physics.isCurrentlyDragging
      )
      let isActive =
        entry.physics.isAnimating || entry.physics.isCurrentlyDragging || gestureNeedsTick
        || st.isOSMomentumActive || st.springTarget != nil
      result.append(
        VirtualScrollSyncEntry(
          nodeID: nodeID,
          offsetY: entry.physics.offset.y,
          maxY: entry.physics.maxOffset.y,
          isActive: isActive
        )
      )
    }
    return result
  }

  internal func hasPendingVirtualScrollSync(
    thresholds: [NodeID: Double],
    payloadsByID: PayloadTable
  ) -> Bool {
    guard !containers.isEmpty else { return false }
    for (nodeID, entry) in containers where entry.isVirtualScroll {
      let clampedMax =
        entry.physics.maxOffset.y.isFinite ? max(entry.physics.maxOffset.y, 0.0) : 0.0
      let rawY = entry.physics.offset.y.isFinite ? entry.physics.offset.y : 0.0
      let targetY = min(max(rawY, 0.0), clampedMax)
      let delta = abs(targetY - entry.lastSyncedVirtualOffset)
      let threshold = virtualScrollSyncThreshold(
        for: nodeID, explicitThresholds: thresholds, payloadsByID: payloadsByID
      )
      let st = entry.interaction.state
      let gestureNeedsTick = st.needsGestureFrameTick(
        isPhysicsDragging: entry.physics.isCurrentlyDragging
      )
      let isActive =
        entry.physics.isAnimating || entry.physics.isCurrentlyDragging || gestureNeedsTick
        || st.isOSMomentumActive || st.springTarget != nil
      if delta >= threshold || (!isActive && delta > 0.25) {
        return true
      }
    }
    return false
  }

  private func virtualScrollSyncThreshold(
    for nodeID: NodeID,
    explicitThresholds: [NodeID: Double],
    payloadsByID: PayloadTable
  ) -> Double {
    if let explicit = explicitThresholds[nodeID], explicit.isFinite, explicit > 0.0 {
      return max(explicit, 16.0)
    }
    if let firstChildID = payloadsByID[nodeID]?.childIDs.first,
      let rowHeight = payloadsByID[firstChildID]?.layoutRect.height,
      rowHeight.isFinite, rowHeight > 0.0
    {
      return max(Double(rowHeight), 16.0)
    }
    return 16.0
  }

  internal func resolveStickyDeltaY(
    for payload: PresentedNodePayload,
    rect: LayoutRect,
    scrollOrigins: [(id: NodeID, originY: Float)],
    sceneTree: RetainedSceneTree
  ) -> Float {
    guard let pin = payload.visual.stickyPin,
      pin.pinTop.isFinite && pin.minContentY.isFinite && pin.maxContentY.isFinite,
      let entry = containers[pin.scrollContainerID],
      rect.y.isFinite && rect.height.isFinite
    else {
      return 0.0
    }
    let scrollOffsetY = Float(entry.physics.offset.y)
    guard scrollOffsetY.isFinite else { return 0.0 }
    let containerOriginY = resolveScrollOriginY(
      for: pin.scrollContainerID, scrollOrigins: scrollOrigins, sceneTree: sceneTree
    )
    let safeHeight = max(rect.height, 0.0)
    let maxPinY = max(pin.minContentY, pin.maxContentY - safeHeight)
    let desiredContentY = scrollOffsetY + pin.pinTop
    let targetContentY = min(max(desiredContentY, pin.minContentY), maxPinY)
    let targetScreenY = containerOriginY + targetContentY - scrollOffsetY
    let deltaY = targetScreenY - rect.y
    return deltaY.isFinite ? deltaY : 0.0
  }

  private func resolveScrollOriginY(
    for containerID: NodeID,
    scrollOrigins: [(id: NodeID, originY: Float)],
    sceneTree: RetainedSceneTree
  ) -> Float {
    for entry in scrollOrigins.reversed() where entry.id == containerID {
      return entry.originY.isFinite ? entry.originY : 0.0
    }
    if let presentedY = sceneTree.lastPresentedByID[containerID]?.rect.y, presentedY.isFinite {
      return presentedY
    }
    if let layoutY = sceneTree.payloadsByID[containerID]?.layoutRect.y, layoutY.isFinite {
      return layoutY
    }
    return 0.0
  }
}

extension RetainedSceneTree {
  /// Measure both the painted track and its hover region from the presented inner edge.
  /// Virtual lists include the layout border in their content insets.
  fileprivate func indicatorInsets(
    for payload: PresentedNodePayload, spec: ScrollSpec
  ) -> (track: EdgeInsets, covered: EdgeInsets) {
    let width =
      lastPresentedByID[payload.nodeID].map { Float($0.borderWidth) }
      ?? payload.visual.borderWidth
    let border = AppSession.finiteNonNegative(width)
    func coveredEdge(_ inset: Float) -> Float {
      spec.isVirtualScroll ? max(inset, border) : inset + border
    }
    let content = spec.contentInsets
    let covered = EdgeInsets(
      top: coveredEdge(content.top), leading: coveredEdge(content.leading),
      bottom: coveredEdge(content.bottom), trailing: coveredEdge(content.trailing)
    )
    let extra = spec.indicatorStyle.indicatorInsets
    let track = EdgeInsets(
      top: extra.top + covered.top, leading: extra.leading + covered.leading,
      bottom: extra.bottom + covered.bottom, trailing: extra.trailing + covered.trailing
    )
    return (track, covered)
  }
}

extension ScrollCoordinator {
  internal func emitOverlayScrollBarsIfNeeded(
    sceneTree: RetainedSceneTree,
    payload: PresentedNodePayload,
    rect: LayoutRect,
    clipState: NodeClipState,
    opacity: Float,
    scale: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard let spec = payload.scrollSpec, spec.scrollShowsIndicators,
      let entry = containers[payload.nodeID]
    else { return }
    let style = spec.indicatorStyle
    let combined = min(max(entry.bar.state.opacity * opacity, 0), 1)
    guard combined > 0.001 else { return }
    let alpha = entry.indicatorHovered ? style.hoverOpacity : style.opacity
    let insets = sceneTree.indicatorInsets(for: payload, spec: spec)
    for index in 0..<2 {
      guard
        let geometry = Self.barGeometry(
          containerRect: rect, contentSize: entry.physics.contentSize, offset: entry.physics.offset,
          axis: index == 0 ? .vertical : .horizontal, axisLock: entry.physics.axisLock,
          thumbWidth: style.thumbWidth, insets: insets.track,
          contentInsets: insets.covered
        )
      else { continue }
      if !style.trackless {
        Self.emitIndicator(
          geometry.track, clipPx: clipState.contentClipPx, opacity: combined, alpha: 0.10,
          radius: style.cornerRadius, scale: scale, into: &instances
        )
      }
      Self.emitIndicator(
        geometry.thumb, clipPx: clipState.contentClipPx, opacity: combined, alpha: alpha,
        radius: style.cornerRadius, scale: scale, into: &instances
      )
    }
  }

  private static func emitIndicator(
    _ rect: LayoutRect,
    clipPx: SIMD4<Float>,
    opacity: Float,
    alpha: Float,
    radius: Float,
    scale: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    let rectPx = SIMD4<Float>(
      rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale)
    guard rectPx.z > 0, rectPx.w > 0, alpha > 0 else { return }
    let radiusPx = min(radius, min(rect.width, rect.height) * 0.5) * scale
    let fill = Color.srgb(red: 0.55, green: 0.57, blue: 0.62, alpha: alpha * opacity)
    let border = Color.srgb(red: 0.12, green: 0.13, blue: 0.16, alpha: min(0.18, alpha) * opacity)
    var inst = GPUInstance.roundedRect(
      rect: rectPx, radius: radiusPx, fill: fill, border: border,
      borderWidth: max(0.5 * scale, 0.5), clip: clipPx
    )
    inst.params.z = 0.5
    inst.params.w = opacity
    instances.append(inst)
  }

  internal nonisolated static func computeScrollBarThumb(
    containerRect rect: LayoutRect,
    contentSize: SIMD2<Double>,
    offset: SIMD2<Double>,
    axis: ScrollBarAxis,
    axisLock: ScrollAxisLock = .none,
    style: ScrollIndicatorStyle = .init()
  ) -> LayoutRect? {
    barGeometry(
      containerRect: rect, contentSize: contentSize, offset: offset, axis: axis, axisLock: axisLock,
      thumbWidth: style.thumbWidth, insets: style.indicatorInsets
    )?.thumb
  }

  fileprivate nonisolated static func barGeometry(
    containerRect rect: LayoutRect,
    contentSize: SIMD2<Double>,
    offset: SIMD2<Double>,
    axis: ScrollBarAxis,
    axisLock: ScrollAxisLock,
    thumbWidth: Float,
    insets: EdgeInsets,
    contentInsets: EdgeInsets = .zero
  ) -> (thumb: LayoutRect, track: LayoutRect)? {
    guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
      rect.width > insets.horizontal, rect.height > insets.vertical, thumbWidth > 0
    else { return nil }
    let hasVertical =
      axisLock != .horizontal && contentSize.y.isFinite
      && contentSize.y > Double(rect.height) + Self.scrollBarScrollableThreshold
    let hasHorizontal =
      axisLock != .vertical && contentSize.x.isFinite
      && contentSize.x > Double(rect.width) + Self.scrollBarScrollableThreshold
    let vertical = axis == .vertical
    guard vertical ? hasVertical : hasHorizontal else { return nil }
    let width = Double(rect.width - insets.horizontal)
    let height = Double(rect.height - insets.vertical)
    let x = Double(rect.x) + Double(insets.leading)
    let y = Double(rect.y) + Double(insets.top)
    let cross = vertical ? width : height
    let thickness = min(Double(thumbWidth), cross)
    let side = (vertical ? x : y) + max(0, cross - Self.scrollBarTrackMargin - thickness)
    let clearance = hasVertical && hasHorizontal ? Self.scrollBarTrackMargin + thickness : 0
    let start = (vertical ? y : x) + Self.scrollBarTrackPad
    let length = (vertical ? height : width) - 2 * Self.scrollBarTrackPad - clearance
    guard length > 0 else { return nil }
    // Exclude overlay chrome from both extents to measure the visible fraction without
    // changing the scroll range. Indicator-only margins shorten just the track.
    let covered = Double(vertical ? contentInsets.vertical : contentInsets.horizontal)
    let span = computeThumbSpan(
      origin: start, trackLength: length,
      viewportExtent: Double(vertical ? rect.height : rect.width) - covered,
      contentExtent: (vertical ? contentSize.y : contentSize.x) - covered,
      offset: vertical ? offset.y : offset.x
    )
    func segment(_ position: Double, _ extent: Double) -> LayoutRect {
      LayoutRect(
        x: Float(vertical ? side : position), y: Float(vertical ? position : side),
        width: Float(vertical ? thickness : extent), height: Float(vertical ? extent : thickness)
      )
    }
    return (segment(span.position, span.length), segment(start, length))
  }

  private nonisolated static func computeThumbSpan(
    origin: Double,
    trackLength: Double,
    viewportExtent: Double,
    contentExtent: Double,
    offset: Double
  ) -> (position: Double, length: Double) {
    let maxScroll = max(contentExtent - viewportExtent, 1e-6)
    let minimum = min(Self.scrollBarMinBaseThumb, trackLength / 2)
    let baseThumb = max((viewportExtent / contentExtent) * trackLength, minimum)
    let safeOffset = offset.isFinite ? offset : 0.0
    let overshoot: Double
    if safeOffset < 0.0 {
      overshoot = -safeOffset
    } else if safeOffset > maxScroll {
      overshoot = safeOffset - maxScroll
    } else {
      overshoot = 0.0
    }
    // The offset is already rubber-banded. Compress by at most one point per visible
    // point of stretch and ease into the minimum length, keeping the outer cap pinned.
    let floor = min(Self.scrollBarMinScrunchedThumb, baseThumb)
    let room = baseThumb - floor
    let thumbLength = overshoot > 0 ? floor + room * (room / (room + overshoot)) : baseThumb
    let thumbPos: Double
    if safeOffset <= 0.0 {
      thumbPos = origin
    } else if safeOffset >= maxScroll {
      thumbPos = origin + (trackLength - thumbLength)
    } else {
      let progress = safeOffset / maxScroll
      thumbPos = origin + progress * (trackLength - thumbLength)
    }
    return (position: thumbPos, length: thumbLength)
  }
}

extension RenderPipeline {
  /// Use the same inset track as the painter, in the hit's inverse-transformed coordinates.
  package func isOverIndicator(_ hit: PickHit, at point: SIMD2<Float>) -> Bool {
    guard let payload = sceneTree.payloadsByID[hit.nodeID],
      let spec = payload.scrollSpec, spec.scrollShowsIndicators,
      let entry = scroll.containers[hit.nodeID]
    else { return false }
    let local = hit.transform.inverse?.apply(to: point) ?? point
    let insets = sceneTree.indicatorInsets(for: payload, spec: spec)
    for index in 0..<2 {
      guard
        let track = ScrollCoordinator.barGeometry(
          containerRect: hit.rect, contentSize: entry.physics.contentSize,
          offset: entry.physics.offset,
          axis: index == 0 ? .vertical : .horizontal, axisLock: entry.physics.axisLock,
          thumbWidth: spec.indicatorStyle.thumbWidth, insets: insets.track,
          contentInsets: insets.covered
        )?.track
      else { continue }
      if local.x >= track.x && local.x < track.x + track.width,
        local.y >= track.y && local.y < track.y + track.height
      {
        return true
      }
    }
    return false
  }
}
