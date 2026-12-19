package import SerenaCore
private import SerenaLayout
private import SerenaMotion
private import SerenaRender

/// Position along the rendered track, in inverse-transformed logical points. The hit
/// region extends across the slot, including the space between the thumb and the edge.
private struct IndicatorSample {
  let id: NodeID
  let axis: ScrollBarAxis
  let inside: Bool
  let hovering: Bool
  let position: Double
  let thumbStart: Double
  let thumbLength: Double
  let travel: Double

  var index: Int { axis == .vertical ? 1 : 0 }

  init?(hit: PickHit, geometry: ScrollBarGeometry, axis: ScrollBarAxis, point: SIMD2<Float>) {
    guard let local = hit.transform.inverse?.apply(to: point), local.x.isFinite, local.y.isFinite
    else { return nil }
    id = hit.nodeID
    self.axis = axis
    let slot = geometry.hitRegion
    // AppKit starts expanding two points before the slot can intercept clicks.
    let x = axis == .vertical ? 2 : Float.zero
    let y = axis == .horizontal ? 2 : Float.zero
    hovering =
      local.x >= slot.x - x && local.x < slot.x + slot.width
      && local.y >= slot.y - y && local.y < slot.y + slot.height
    inside = hovering && local.x >= slot.x && local.y >= slot.y
    let i = axis == .vertical ? 1 : 0
    let origin = Double(geometry.track.origin[i])
    position = Double(local[i]) - origin
    thumbStart = Double(geometry.thumb.origin[i]) - origin
    thumbLength = Double(geometry.thumb.size[i])
    travel = Double(geometry.track.size[i]) - thumbLength
    guard travel.isFinite, travel > 0, position.isFinite, thumbStart.isFinite else { return nil }
  }

  func press(
    in entry: inout ScrollContainerEntry, jump: Bool
  ) -> ScrollIndicatorMachine.Mode {
    let limit = entry.physics.maxOffset[index]
    let offset = entry.physics.offset[index]
    if position >= thumbStart && position < thumbStart + thumbLength {
      // Use the exact normalized offset to prevent a subpixel rounding jump on release.
      let grab = position - offset / limit * travel
      return .drag(axis, grab: grab)
    }
    if jump {
      let grab = thumbLength / 2
      drag(in: &entry, grab: grab)
      return .drag(axis, grab: grab)
    }
    let sign = position < thumbStart ? -1.0 : 1.0
    return .page(axis, direction: sign, stop: pageStop(direction: sign))
  }

  /// Normalized offset at which the leading edge of the advancing thumb reaches the pointer.
  func pageStop(direction: Double) -> Double {
    min(max((position - (direction > 0 ? thumbLength : 0)) / travel, 0), 1)
  }

  func drag(in entry: inout ScrollContainerEntry, grab: Double) {
    let fraction = min(max((position - grab) / travel, 0), 1)
    entry.physics.offset[index] = fraction * entry.physics.maxOffset[index]
  }
}

extension RenderPipeline {
  /// Descendants paint before their enclosing overlay. An unrelated sibling covering a
  /// scroll view takes precedence, even if the scroll view also occurs in the pick stack.
  private func indicatorTarget(
    hits: [PickHit], point: SIMD2<Float>?, frontmost: NodeID?, pressing: Bool = false
  ) -> IndicatorSample? {
    guard let point, !hits.isEmpty else { return nil }
    // Start at the raw frontmost node. Only eligible ancestors can claim a press,
    // even if a disabled descendant was omitted from the interactive hits.
    var cursor = frontmost ?? hits.first?.nodeID
    var target: IndicatorSample?
    for _ in 0..<sceneTree.payloadsByID.count {
      guard let id = cursor, let payload = sceneTree.payloadsByID[id] else { break }
      cursor = payload.parentID
      guard let entry = scroll.containers[id], !entry.disabled,
        entry.bar.state.phase == .visible || entry.bar.state.phase == .holding,
        let spec = payload.scrollSpec,
        spec.indicatorStyle.opacity > 0 || !spec.indicatorStyle.trackless,
        let hit = hits.first(where: { $0.nodeID == id })
      else { continue }
      for index in 0..<2 {
        let axis: ScrollBarAxis = index == 0 ? .vertical : .horizontal
        if let geometry = indicatorGeometry(hit, axis: axis),
          let sample = IndicatorSample(hit: hit, geometry: geometry, axis: axis, point: point),
          entry.physics.maxOffset[sample.index] > ScrollInteractionMachine.scrollableAxisThreshold,
          pressing ? sample.inside : sample.hovering
        {
          target = sample
          break
        }
      }
    }
    return target
  }

  private func indicatorTime(_ timestamp: Double) -> Double {
    let previous = lastTimestamp ?? 0
    return max(SceneCommit.sanitizeTimestamp(timestamp, fallback: previous), previous)
  }

  private func enterIndicatorMode(
    _ mode: ScrollIndicatorMachine.Mode, id: NodeID, entry: inout ScrollContainerEntry,
    now: Double, scrolling: Bool = false
  ) {
    let effects = entry.indicator.send(
      .enter(mode, now: now, immediate: scrolling || motionScene.reducedMotion))
    effects.forEachEffect { effect in
      switch effect {
      case .arrestMomentum:
        _ = scroll.applyInteractionEvent(
          .arrestMomentum(timestamp: now), entry: &entry, fallbackTimestamp: now)
      case .hold: _ = scroll.markScrollBarActive(&entry, at: now, fallback: now)
      case .release: _ = scroll.notifyScrollBarSettled(&entry, at: now)
      case .page(let animated): scroll.pageIndicator(&entry, at: now, animated: animated)
      }
    }
    scroll.store(entry, for: id)
    backend.invalidateDamage()
  }

  @discardableResult
  package func updateIndicatorHover(
    hits: [PickHit], at point: SIMD2<Float>?, timestamp: Double, scrolling: Bool = false,
    frontmost: NodeID? = nil
  ) -> (target: NodeID?, changed: Bool) {
    let current = scroll.trackedIndicator
    if let current, scroll.containers[current]?.indicator.state.mode.captured == true {
      return (current, false)
    }
    let now = indicatorTime(timestamp)
    let sample = indicatorTarget(hits: hits, point: point, frontmost: frontmost)
    if let current, current != sample?.id, var entry = scroll.containers[current] {
      enterIndicatorMode(.idle, id: current, entry: &entry, now: now)
    }
    guard let sample, var entry = scroll.containers[sample.id] else {
      return (nil, current != nil)
    }
    if sample.axis == entry.indicator.state.mode.axis,
      !scrolling || entry.indicatorExpansion(for: sample.axis) == 1
    {
      return (sample.id, false)
    }
    enterIndicatorMode(
      .hover(sample.axis), id: sample.id, entry: &entry, now: now, scrolling: scrolling)
    return (sample.id, true)
  }

  package func beginIndicatorPress(
    hits: [PickHit], at point: SIMD2<Float>, timestamp: Double, jump: Bool,
    deferUntilPresented: Bool = false, frontmost: NodeID? = nil
  ) -> NodeID? {
    guard
      let sample = indicatorTarget(
        hits: hits, point: point, frontmost: frontmost, pressing: true),
      var entry = scroll.containers[sample.id]
    else { return nil }
    let now = indicatorTime(timestamp)
    if let current = scroll.trackedIndicator, var previous = scroll.containers[current] {
      guard !previous.indicator.state.mode.captured else { return nil }
      if current != sample.id {
        enterIndicatorMode(.idle, id: current, entry: &previous, now: now)
      }
    }
    let bounds = entry.physics.maxOffset
    entry.physics.offset.x = min(max(entry.physics.offset.x, 0), bounds.x)
    entry.physics.offset.y = min(max(entry.physics.offset.y, 0), bounds.y)
    let mode = sample.press(in: &entry, jump: jump)
    enterIndicatorMode(mode, id: sample.id, entry: &entry, now: now)
    if deferUntilPresented { scroll.awaitingScrollPresentation = true }
    return sample.id
  }

  @discardableResult
  package func continueIndicatorPress(
    for id: NodeID, at point: SIMD2<Float>, timestamp: Double, deferUntilPresented: Bool = false
  ) -> Bool {
    updateIndicatorPress(
      for: id, at: point, timestamp: timestamp, ending: false,
      deferUntilPresented: deferUntilPresented)
  }

  /// A missing position cancels capture without applying a synthetic final delta.
  @discardableResult
  package func endIndicatorPress(
    for id: NodeID, at point: SIMD2<Float>?, timestamp: Double, deferUntilPresented: Bool = false
  ) -> Bool {
    updateIndicatorPress(
      for: id, at: point, timestamp: timestamp, ending: true,
      deferUntilPresented: deferUntilPresented)
  }

  private func updateIndicatorPress(
    for id: NodeID, at point: SIMD2<Float>?, timestamp: Double, ending: Bool,
    deferUntilPresented: Bool
  ) -> Bool {
    guard var entry = scroll.containers[id], entry.indicator.state.mode.captured,
      let axis = entry.indicator.state.mode.axis
    else { return false }
    let now = indicatorTime(timestamp)
    if deferUntilPresented { scroll.awaitingScrollPresentation = true }
    // Capture survives lateral movement outside the viewport. Refresh the transform and
    // travel on every event so resizing and virtual list remounts keep their live range.
    guard let point, let hit = hitEntries.first(where: { $0.nodeID == id }),
      let geometry = indicatorGeometry(PickHit(hit), axis: axis),
      let sample = IndicatorSample(hit: PickHit(hit), geometry: geometry, axis: axis, point: point)
    else {
      enterIndicatorMode(.idle, id: id, entry: &entry, now: now)
      return true
    }
    if case .drag(_, let grab) = entry.indicator.state.mode {
      sample.drag(in: &entry, grab: grab)
    } else if case .page(_, let direction, _) = entry.indicator.state.mode {
      let stop = sample.inside ? sample.pageStop(direction: direction) : nil
      entry.indicator.send(.movePage(stop: stop))
    }
    if ending {
      let hovering = sample.hovering && hit.contains(point)
      enterIndicatorMode(hovering ? .hover(axis) : .idle, id: id, entry: &entry, now: now)
    } else {
      scroll.store(entry, for: id)
      backend.invalidateDamage()
    }
    return true
  }
}

extension ScrollCoordinator {
  /// Begin at the projected destination so repeated pages do not lose distance to easing.
  /// Stop as soon as the pending step will place the thumb under the pointer.
  internal func pageIndicator(
    _ entry: inout ScrollContainerEntry, at now: Double, animated: Bool
  ) {
    guard case .page(let axis, let direction, let stop) = entry.indicator.state.mode else { return }
    let index = axis == .vertical ? 1 : 0
    let limit = entry.physics.maxOffset[index]
    var target = entry.interaction.state.springTarget?.target ?? entry.physics.offset
    guard (stop * limit - target[index]) * direction > 0 else {
      entry.indicator.send(.stopPaging)
      return
    }
    // AppKit leaves ten points of the previous page in the viewport.
    let step = max(entry.physics.viewportSize[index] - 10, 1)
    target[index] = min(max(target[index] + direction * step, 0), limit)
    if (stop * limit - target[index]) * direction <= 0 { entry.indicator.send(.stopPaging) }
    if animated {
      _ = applyInteractionEvent(
        .indicatorPage(timestamp: now, target: target), entry: &entry, fallbackTimestamp: now)
    } else {
      entry.physics.offset = target
    }
  }
}
