import SerenaCore

/// Hover holds a visible overlay, while a press owns the offset. Once revealed, the
/// track and thumb retain their expanded shape through the overlay's final fade.
internal enum ScrollIndicatorMachine: StateMachine {
  internal static let dwell = 0.05
  internal static let widthDelay = 0.03
  internal static let expansionDuration = 0.10

  internal enum Mode: BitwiseCopyable, Sendable {
    case idle
    case hover(ScrollBarAxis)
    case drag(ScrollBarAxis, grab: Double)
    case page(ScrollBarAxis, direction: Double, stop: Double)

    var axis: ScrollBarAxis? {
      switch self {
      case .idle: nil
      case .hover(let axis), .drag(let axis, _), .page(let axis, _, _): axis
      }
    }

    var captured: Bool {
      switch self {
      case .idle, .hover: false
      case .drag, .page: true
      }
    }
  }

  internal enum Appearance: BitwiseCopyable, Sendable, Equatable {
    case thin
    case waiting(deadline: Double, attempt: Attempt)
    case expanding(ScrollBarAxis, start: Double, fraction: Float, attempt: Attempt)
    case expanded(ScrollBarAxis)

    var track: ScrollBarAxis? {
      switch self {
      case .thin, .waiting: nil
      case .expanding(let axis, _, _, _), .expanded(let axis): axis
      }
    }

    var attempt: Attempt? {
      switch self {
      case .thin, .expanded: nil
      case .expanding(_, _, _, let attempt), .waiting(_, let attempt): attempt
      }
    }
  }

  internal struct PageTimer: BitwiseCopyable, Sendable {
    let deadline: Double
    let attempt: Attempt
    let animated: Bool
  }

  internal struct State: BitwiseCopyable, Sendable {
    var pageTimer: PageTimer?
    var mode = Mode.idle
    var appearance = Appearance.thin

    mutating func advance(to now: Double, attempt: Attempt) {
      if case .waiting(let deadline, _) = appearance, now >= deadline, let axis = mode.axis {
        appearance = .expanding(axis, start: deadline + widthDelay, fraction: 0, attempt: attempt)
      }
      guard case .expanding(let axis, let start, _, _) = appearance else { return }
      let elapsed = max(0, now - start)
      if elapsed >= expansionDuration {
        appearance = .expanded(axis)
      } else {
        let t = Float(elapsed / expansionDuration)
        appearance = .expanding(axis, start: start, fraction: t * (2 - t), attempt: attempt)
      }
    }
  }

  internal enum Event: Sendable {
    case enter(Mode, now: Double, immediate: Bool)
    case tick(Attempt, now: Double)
    case repeatPage(Attempt, now: Double)
    case movePage(stop: Double?)
    case stopPaging
    case reset
  }

  internal enum Effect: Sendable {
    case arrestMomentum
    case hold
    case release
    case page(animated: Bool)
  }

  internal static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .enter(let mode, let now, let immediate):
      var effects = Effects<Effect>.none
      // A long drag can outlast the momentum watchdog. Fence samples again on
      // release, leaving a track click's pending page animation intact.
      if case .drag = state.mode {
        effects.append(.arrestMomentum)
      } else if mode.captured {
        effects.append(.arrestMomentum)
      }
      state.mode = mode
      state.pageTimer = nil
      guard let axis = mode.axis else {
        if case .waiting = state.appearance { state.appearance = .thin }
        effects.append(.release)
        return effects
      }
      if immediate || mode.captured {
        state.appearance = .expanded(axis)
      } else if state.appearance.track != axis {
        state.appearance = .waiting(deadline: now + dwell, attempt: sequence.next())
      }
      effects.append(.hold)
      if case .page = mode {
        state.pageTimer = PageTimer(
          deadline: now + 0.5, attempt: sequence.next(), animated: !immediate)
        effects.append(.page(animated: !immediate))
      }
      return effects
    case .movePage(let stop):
      guard case .page(let axis, let direction, _) = state.mode, let stop else {
        state.pageTimer = nil
        return .none
      }
      state.mode = .page(axis, direction: direction, stop: stop)
    case .stopPaging:
      state.pageTimer = nil
    case .repeatPage(let attempt, let now):
      guard let timer = state.pageTimer, timer.attempt == attempt, now >= timer.deadline else {
        return .none
      }
      let next = timer.deadline + 0.05
      state.pageTimer = PageTimer(
        deadline: next > now ? next : now + 0.05, attempt: sequence.next(), animated: timer.animated
      )
      return .one(.page(animated: timer.animated))
    case .tick(let attempt, let now):
      guard state.appearance.attempt == attempt else { return .none }
      state.advance(to: now, attempt: attempt)
    case .reset:
      state = State()
    }
    return .none
  }
}

extension ScrollContainerEntry {
  internal func indicatorExpansion(for axis: ScrollBarAxis) -> Float {
    guard indicatorTrackVisible(for: axis) else { return 0 }
    if case .expanding(_, _, let fraction, _) = indicator.state.appearance { return fraction }
    return 1
  }

  internal func indicatorTrackVisible(for axis: ScrollBarAxis) -> Bool {
    indicator.state.appearance.track == axis
  }
}
