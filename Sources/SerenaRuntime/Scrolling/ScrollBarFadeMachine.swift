package import SerenaCore

/// Axis for an overlay scrollbar thumb computed by `RenderPipeline.computeScrollBarThumb`.
@frozen
package enum ScrollBarAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case vertical = 0
  case horizontal = 1
}

/// Lifecycle phase of a 120 Hz GPU overlay scrollbar indicator.
@frozen
package enum ScrollBarOverlayPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case hidden = 0
  case visible = 1
  case holding = 2
  case fadingOut = 3
}

/// Per-container overlay scrollbar fade snapshot exposed by `RenderPipeline`.
@frozen
package struct ScrollBarOverlayState: BitwiseCopyable, Sendable, Equatable {
  package static let holdDuration: Double = 0.50
  package static let fadeOutDuration: Double = 0.25

  package var opacity: Float = 0.0
  package var lastActiveTimestamp: Double = 0.0
  package var phase: ScrollBarOverlayPhase = .hidden

  package init(
    opacity: Float = 0.0,
    lastActiveTimestamp: Double = 0.0,
    phase: ScrollBarOverlayPhase = .hidden
  ) {
    self.opacity = opacity
    self.lastActiveTimestamp = lastActiveTimestamp
    self.phase = phase
  }
}

/// Overlay indicators appear at full opacity on the first scroll frame. The post-scroll
/// hold sleeps until its deadline, then the track and thumb fade together.
package enum ScrollBarFadeMachine: PureStateMachine {
  package enum Mode: BitwiseCopyable, Sendable, Equatable {
    case hidden
    case presenting(timestamp: Double?)
    case visible
    case holding(startTime: Double)
    case fadingOut(startTime: Double, opacity: Float)
  }

  package struct State: BitwiseCopyable, Sendable, Equatable {
    package var mode: Mode = .hidden
    package var lastActiveTimestamp: Double = 0

    package init(mode: Mode = .hidden, lastActiveTimestamp: Double = 0) {
      self.mode = mode
      self.lastActiveTimestamp = lastActiveTimestamp
    }

    package var phase: ScrollBarOverlayPhase {
      switch mode {
      case .hidden: .hidden
      case .presenting, .visible: .visible
      case .holding: .holding
      case .fadingOut: .fadingOut
      }
    }

    package var opacity: Float {
      switch mode {
      case .hidden: 0
      case .presenting, .visible, .holding: 1
      case .fadingOut(_, let opacity): opacity
      }
    }

    package var isHidden: Bool { phase == .hidden }

    package var needsAnimationTick: Bool {
      switch mode {
      case .presenting, .holding, .fadingOut: true
      case .hidden, .visible: false
      }
    }

    package var overlayState: ScrollBarOverlayState? {
      guard !isHidden else { return nil }
      return ScrollBarOverlayState(
        opacity: opacity, lastActiveTimestamp: lastActiveTimestamp, phase: phase)
    }
  }

  package enum Event: Sendable, Equatable {
    case activity(timestamp: Double?, fallbackTimestamp: Double)
    case settled(timestamp: Double, isScrollActive: Bool)
    case tick(now: Double, isScrollActive: Bool)
    case reset
  }

  package enum Effect: Sendable, Equatable {
    case scheduleFrame
    case becameVisible
    case becameHidden
  }

  package static func step(
    state: inout State, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .activity(let timestamp, let fallback):
      state.lastActiveTimestamp = timestamp ?? fallback
      state.mode = .presenting(timestamp: timestamp)
      return .one(.scheduleFrame)
    case .settled(let timestamp, let isScrollActive):
      guard !isScrollActive, state.phase == .visible else { return .none }
      state.mode = .holding(startTime: timestamp)
      return .one(.scheduleFrame)
    case .tick(let now, let isScrollActive):
      return stepTick(state: &state, now: now, isScrollActive: isScrollActive)
    case .reset:
      let wasVisible = !state.isHidden
      state = State()
      return wasVisible ? .one(.becameHidden) : .none
    }
  }

  private static func stepTick(
    state: inout State, now: Double, isScrollActive: Bool
  ) -> Effects<Effect> {
    guard !state.isHidden else { return .none }
    if case .presenting(nil) = state.mode { state.lastActiveTimestamp = now }
    if isScrollActive {
      if case .visible = state.mode { return .none }
      state.mode = .visible
      return .one(.becameVisible)
    }
    switch state.mode {
    case .presenting: state.mode = .holding(startTime: state.lastActiveTimestamp)
    case .visible: state.mode = .holding(startTime: now)
    default: break
    }
    let fadeStart: Double
    switch state.mode {
    case .holding(let start): fadeStart = start + ScrollBarOverlayState.holdDuration
    case .fadingOut(let start, _): fadeStart = start
    default: return .none
    }
    guard now >= fadeStart else { return .one(.scheduleFrame) }
    let progress = (now - fadeStart) / ScrollBarOverlayState.fadeOutDuration
    if progress >= 1 {
      state.mode = .hidden
      return .one(.becameHidden)
    }
    let alpha = 1 - progress * progress * (3 - 2 * progress)
    state.mode = .fadingOut(startTime: fadeStart, opacity: Float(alpha))
    return .one(.scheduleFrame)
  }
}
