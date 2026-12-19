import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

/// Track and thumb share the scroll container's untransformed coordinate space.
/// The hit region includes the slot's padding, so users can grab at the window edge.
internal struct ScrollBarGeometry: BitwiseCopyable, Sendable {
  let thumb: LayoutRect
  let track: LayoutRect
  let hitRegion: LayoutRect

  /// Snap only the painting. The pointer maps continuously through the unrounded travel.
  /// The two axes round toward opposite ends of the track on a flipped display.
  func paintedThumb(axis: ScrollBarAxis, scale: Float) -> LayoutRect {
    let vertical = axis == .vertical
    let i = vertical ? 1 : 0
    let extent = thumb.size[i]
    let length = max((extent * scale).rounded(.down) / scale, min(extent, 1 / scale))
    let travel = track.size[i] - extent
    let distance = thumb.origin[i] - track.origin[i]
    let position = (distance * scale).rounded(vertical ? .down : .up) / scale
    let limit = track.size[i] - length
    let start = track.origin[i] + (distance >= travel ? limit : min(max(position, 0), limit))
    if vertical {
      return LayoutRect(x: thumb.x, y: start, width: thumb.width, height: length)
    }
    return LayoutRect(x: start, y: thumb.y, width: length, height: thumb.height)
  }
}

extension ScrollCoordinator {
  private nonisolated static let scrollBarTrackMargin: Double = 3.0
  private nonisolated static let scrollBarTrackPad: Double = 3.0
  private nonisolated static let scrollBarExpansion: Double = 5.0
  private nonisolated static let scrollBarMinBaseThumb: Double = 26.0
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
        || st.isOSMomentumActive || st.springTarget != nil || entry.indicator.state.mode.captured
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
        || st.isOSMomentumActive || st.springTarget != nil || entry.indicator.state.mode.captured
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
      top: max(border, extra.top + covered.top),
      leading: max(border, extra.leading + covered.leading),
      bottom: max(border, extra.bottom + covered.bottom),
      trailing: max(border, extra.trailing + covered.trailing)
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
    let painter = ScrollBarPainter(
      style: style, clip: clipState.contentClipPx, opacity: combined, scale: scale)
    let insets = sceneTree.indicatorInsets(for: payload, spec: spec)
    for index in 0..<2 {
      let axis: ScrollBarAxis = index == 0 ? .vertical : .horizontal
      let expansion = entry.indicatorExpansion(for: axis)
      guard
        let geometry = Self.barGeometry(
          containerRect: rect, contentSize: entry.physics.contentSize, offset: entry.physics.offset,
          axis: axis, axisLock: entry.physics.axisLock, thumbWidth: style.thumbWidth,
          insets: insets.track, contentInsets: insets.covered, expansion: expansion
        )
      else { continue }
      painter.emit(
        geometry, axis: axis, expansion: expansion,
        trackVisible: entry.indicatorTrackVisible(for: axis), into: &instances)
    }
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

  internal nonisolated static func barGeometry(
    containerRect rect: LayoutRect,
    contentSize: SIMD2<Double>,
    offset: SIMD2<Double>,
    axis: ScrollBarAxis,
    axisLock: ScrollAxisLock,
    thumbWidth: Float,
    insets: EdgeInsets,
    contentInsets: EdgeInsets = .zero,
    expansion: Float = 0
  ) -> ScrollBarGeometry? {
    guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
      (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite,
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
    // The hit strip reaches from the expanded thumb's inner edge to the viewport edge.
    let slot = Double(thumbWidth) + Self.scrollBarTrackMargin + Self.scrollBarExpansion
    // The expanded width appears only when the last whole point of growth is complete.
    let growth = (Self.scrollBarExpansion * Double(expansion)).rounded(.down)
    let thickness = min(Double(thumbWidth) + growth, cross)
    let side = (vertical ? x : y) + max(0, cross - Self.scrollBarTrackMargin - thickness)
    // A fixed corner reservation keeps the thumb's travel stable as either axis expands.
    let clearance = hasVertical && hasHorizontal ? slot : 0
    let origin = vertical ? y : x
    let extent = (vertical ? height : width) - clearance
    let start = origin + Self.scrollBarTrackPad
    let length = extent - 2 * Self.scrollBarTrackPad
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
    func segment(
      _ position: Double, _ extent: Double, side: Double, thickness: Double
    ) -> LayoutRect {
      LayoutRect(
        x: Float(vertical ? side : position), y: Float(vertical ? position : side),
        width: Float(vertical ? thickness : extent), height: Float(vertical ? extent : thickness)
      )
    }
    return ScrollBarGeometry(
      thumb: segment(span.position, span.length, side: side, thickness: thickness),
      track: segment(start, length, side: side, thickness: thickness),
      hitRegion: segment(
        origin, extent, side: (vertical ? x : y) + max(0, cross - slot),
        thickness: min(slot, cross))
    )
  }

  private nonisolated static func computeThumbSpan(
    origin: Double,
    trackLength: Double,
    viewportExtent: Double,
    contentExtent: Double,
    offset: Double
  ) -> (position: Double, length: Double) {
    let maxScroll = max(contentExtent - viewportExtent, 1e-6)
    let safeOffset = offset.isFinite ? offset : 0.0
    let clamped = min(max(safeOffset, 0), maxScroll)
    // Rubber banding exposes space beyond the document. Measure only the portion still
    // visible, retaining the same minimum and pinning the cap to the stretched edge.
    let visible = max(viewportExtent - abs(safeOffset - clamped), 0)
    let minimum = min(Self.scrollBarMinBaseThumb, trackLength / 2)
    let length = max((visible / contentExtent) * trackLength, minimum)
    let position = origin + (clamped / maxScroll) * (trackLength - length)
    return (position, length)
  }
}

extension RenderPipeline {
  internal func indicatorGeometry(_ hit: PickHit, axis: ScrollBarAxis) -> ScrollBarGeometry? {
    guard let payload = sceneTree.payloadsByID[hit.nodeID],
      let spec = payload.scrollSpec, spec.scrollShowsIndicators,
      let entry = scroll.containers[hit.nodeID]
    else { return nil }
    let insets = sceneTree.indicatorInsets(for: payload, spec: spec)
    return ScrollCoordinator.barGeometry(
      containerRect: hit.rect, contentSize: entry.physics.contentSize, offset: entry.physics.offset,
      axis: axis, axisLock: entry.physics.axisLock, thumbWidth: spec.indicatorStyle.thumbWidth,
      insets: insets.track, contentInsets: insets.covered,
      expansion: entry.indicatorExpansion(for: axis)
    )
  }
}

private struct ScrollBarPainter {
  let style: ScrollIndicatorStyle
  let clip: SIMD4<Float>
  let opacity: Float
  let scale: Float

  func emit(
    _ geometry: ScrollBarGeometry,
    axis: ScrollBarAxis,
    expansion: Float,
    trackVisible: Bool,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    let ink: Color = style.isDark ? .white : .black
    // The track and thumb expand together, leaving the outer three points clear.
    // Linear source-over alphas reproduce sRGB 243 over white and 42 over dark gray (31).
    if !style.trackless || trackVisible {
      let fill = ink.scaledOpacity(by: opacity * (style.isDark ? 0.0096 : 0.104))
      emitSegment(geometry.track, fill: fill, into: &instances)
    }
    let alpha = style.opacity + (style.hoverOpacity - style.opacity) * expansion
    guard alpha > 0 else { return }
    let fill = ink.scaledOpacity(by: alpha * opacity)
    emitSegment(geometry.paintedThumb(axis: axis, scale: scale), fill: fill, into: &instances)
  }

  private func emitSegment(
    _ segment: LayoutRect, fill: Color, into instances: inout UniqueArray<GPUInstance>
  ) {
    let cap = min(segment.width, segment.height) * 0.5
    let radius = min(style.radiusOverride ?? cap, cap)
    instances.append(
      .roundedRect(rect: segment.simd * scale, radius: radius * scale, fill: fill, clip: clip)
    )
  }
}
