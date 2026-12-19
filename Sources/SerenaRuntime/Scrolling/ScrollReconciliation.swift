import SerenaCore
import SerenaMotion

extension ScrollContainerEntry {
  internal init(spec: ScrollSpec) {
    physics = ScrollPhysics(
      contentSize: spec.contentSize, viewportSize: spec.viewportSize,
      decay: .normal, bounceSpring: .scrollBounce, axisLock: spec.axisLock, alwaysBounce: false
    )
    if spec.isVirtualScroll {
      physics.offset.y = min(spec.virtualScrollBaseOffset, physics.maxOffset.y)
    } else if let anchor = spec.initialAnchor {
      physics.offset = spec.anchoredOffset(anchor, bounds: physics.maxOffset)
    }
    showsIndicators = spec.scrollShowsIndicators
    isVirtualScroll = spec.isVirtualScroll
    virtualBaseOffset = spec.virtualScrollBaseOffset
    lastSyncedVirtualOffset = spec.virtualScrollBaseOffset
    applySettings(spec)
  }

  internal mutating func reconcile(_ spec: ScrollSpec) {
    let previousBounds = physics.maxOffset
    let viewportChanged = physics.viewportSize != spec.viewportSize
    let resized = viewportChanged || physics.contentSize != spec.contentSize
    // A stationary pointer may no longer be over the track after a resize.
    if viewportChanged, indicator.state.pageTimer != nil { indicator.send(.stopPaging) }
    let inMotion = physics.isAnimating || physics.isCurrentlyDragging
    physics.contentSize = spec.contentSize
    physics.viewportSize = spec.viewportSize
    physics.axisLock = spec.axisLock
    showsIndicators = spec.scrollShowsIndicators
    if !showsIndicators {
      bar.send(.reset)
      indicator.send(.reset)
    }
    if let axis = indicator.state.mode.axis {
      let vertical = axis == .vertical
      let locked = spec.axisLock == (vertical ? .horizontal : .vertical)
      let limit = vertical ? physics.maxOffset.y : physics.maxOffset.x
      if spec.disabled || spec.indicatorStyle.thumbWidth <= 0 || locked
        || limit <= ScrollInteractionMachine.scrollableAxisThreshold
      {
        indicator.send(.reset)
      }
    }
    virtualBaseOffset = spec.virtualScrollBaseOffset
    if spec.isVirtualScroll && spec.scrollJumpGeneration != jumpGeneration {
      // A jump explicitly cancels motion, even if the requested position did not change.
      physics.endDrag(velocity: .zero)
      physics.offset.y = min(virtualBaseOffset, physics.maxOffset.y)
      _ = interaction.send(.reset)
      _ = bar.send(.reset)
      indicator.send(.reset)
      lastSyncedVirtualOffset = virtualBaseOffset
    } else {
      let delta = adjustment(spec, previousBounds: previousBounds)
      if delta != .zero || (resized && physics.isCurrentlyDragging) {
        physics.translateOffset(by: delta)
        _ = interaction.send(.translateSpring(by: delta))
      }
      // Unanchored ordinary scroll views settle a content shrink with the physics bounce.
      if !inMotion && (spec.isVirtualScroll || spec.sizeAnchor != nil) {
        let bounds = physics.maxOffset
        physics.offset = SIMD2(
          min(max(physics.offset.x, 0), bounds.x), min(max(physics.offset.y, 0), bounds.y)
        )
      }
    }
    applySettings(spec)
  }

  private mutating func adjustment(
    _ spec: ScrollSpec, previousBounds: SIMD2<Double>
  ) -> SIMD2<Double> {
    if spec.isVirtualScroll {
      guard spec.scrollAdjustmentGeneration != adjustmentGeneration else { return .zero }
      // Several AppActor commits can be coalesced before the render worker applies one.
      let delta = spec.virtualScrollOffsetDelta - cumulativeAdjustment
      guard delta.isFinite, (physics.offset.y + delta).isFinite else { return .zero }
      lastSyncedVirtualOffset = spec.virtualScrollBaseOffset
      return SIMD2(0, delta)
    }
    guard let anchor = spec.sizeAnchor, !indicator.state.mode.captured,
      !physics.isCurrentlyDragging, !physics.isAnimating,
      interaction.state.springTarget == nil
    else { return .zero }
    // A user who has scrolled away from an edge stays at their reading position.
    let before = spec.anchoredOffset(anchor, bounds: previousBounds)
    let after = spec.anchoredOffset(anchor, bounds: physics.maxOffset)
    return SIMD2(
      abs(physics.offset.x - before.x) < 0.5 ? after.x - before.x : 0,
      abs(physics.offset.y - before.y) < 0.5 ? after.y - before.y : 0
    )
  }

  private mutating func applySettings(_ spec: ScrollSpec) {
    observesGeometry = spec.observesGeometry
    disabled = spec.disabled
    contentOrigin = spec.contentOrigin
    adjustmentGeneration = spec.scrollAdjustmentGeneration
    cumulativeAdjustment = spec.virtualScrollOffsetDelta
    jumpGeneration = spec.scrollJumpGeneration
  }
}

extension ScrollSpec {
  fileprivate func anchoredOffset(
    _ anchor: SIMD2<Float>, bounds: SIMD2<Double>
  ) -> SIMD2<Double> {
    SIMD2(
      axisLock == .vertical ? 0 : bounds.x * Double(anchor.x),
      axisLock == .horizontal ? 0 : bounds.y * Double(anchor.y)
    )
  }
}
