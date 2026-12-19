package import SerenaCore
private import SerenaMotion

extension ScrollContainerEntry {
  /// The interaction machine owns the gesture. Physics also covers the time between a
  /// platform momentum handoff and the end of a rubber-band bounce.
  internal var phase: ScrollPhase {
    if indicator.state.mode.captured { return .interacting }
    return switch interaction.state.phase {
    case .mayBegin: .tracking
    case .dragging: .interacting
    case .springAnimation: .animating
    case .osMomentum: .decelerating
    case .inertial, .suppressingOSMomentum, .idle: physics.isAnimating ? .decelerating : .idle
    }
  }

  internal var childOffset: SIMD2<Float> {
    let x = Float(physics.offset.x) - contentOrigin.x
    let y = Float(physics.offset.y - virtualBaseOffset) - contentOrigin.y
    return SIMD2(x.isFinite ? x : 0, y.isFinite ? y : 0)
  }

  internal func geometryDiffers(from other: Self) -> Bool {
    physics.offset != other.physics.offset || physics.viewportSize != other.physics.viewportSize
      || physics.contentSize != other.physics.contentSize || childOffset != other.childOffset
  }
}

extension ScrollCoordinator {
  internal func store(_ entry: ScrollContainerEntry, for id: NodeID) {
    if entry.observesGeometry || entry.phaseObserver != nil {
      let prior = containers[id]
      if entry.observesGeometry && (prior.map { entry.geometryDiffers(from: $0) } ?? true) {
        geometryChanged = true
      }
      if let observer = entry.phaseObserver, let prior, prior.phaseObserver == observer,
        prior.phase != entry.phase
      {
        phaseChanges.append((id, observer, prior.phase, entry.phase))
      }
    }
    if entry.indicator.state.mode.axis != nil {
      trackedIndicator = id
    } else if trackedIndicator == id {
      trackedIndicator = nil
    }
    containers[id] = entry
  }

  internal func drainScrollPhaseChanges(
    keepGeometryPending: Bool
  ) -> [(nodeID: NodeID, from: ScrollPhase, to: ScrollPhase)] {
    if !keepGeometryPending { geometryChanged = false }
    guard !phaseChanges.isEmpty else { return [] }
    var result: [(NodeID, ScrollPhase, ScrollPhase)] = []
    result.reserveCapacity(phaseChanges.count)
    for i in 0..<phaseChanges.count {
      let event = phaseChanges[i]
      guard containers[event.nodeID]?.phaseObserver == event.observer else { continue }
      result.append((event.nodeID, event.from, event.to))
    }
    phaseChanges.removeAll()
    return result
  }
}

extension RenderPipeline {
  package var hasPendingScrollUpdates: Bool {
    scroll.geometryChanged || !scroll.phaseChanges.isEmpty
  }

  /// A wake from an earlier frame can arrive after the next gesture sample. Keep both its
  /// geometry and its ordered transitions pending until the renderer presents that sample.
  package func takeScrollUpdates(
    keepGeometryPending: Bool = false
  ) -> (changed: Bool, phases: [(nodeID: NodeID, from: ScrollPhase, to: ScrollPhase)])? {
    guard !scroll.awaitingScrollPresentation else { return nil }
    let changed = hasPendingScrollUpdates
    return (changed, scroll.drainScrollPhaseChanges(keepGeometryPending: keepGeometryPending))
  }

  /// Child displacement subtracted at paint time, including virtual bases and content alignment.
  package func childScrollOffsets() -> [NodeID: SIMD2<Float>] {
    scroll.containers.mapValues(\.childOffset)
  }
}
