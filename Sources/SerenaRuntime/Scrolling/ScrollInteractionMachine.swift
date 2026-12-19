package import SerenaCore
package import SerenaMotion

/// Spring target for programmatic animated scrolling, snap settling, and discrete wheel steps.
@frozen
package struct ScrollSpringTarget: BitwiseCopyable, Sendable, Equatable {
  package var target: SIMD2<Double>
  package var spring: Spring

  package init(target: SIMD2<Double>, spring: Spring) {
    self.target = target
    self.spring = spring
  }
}

/// Origin of an active scroll gesture driving `ScrollInteractionMachine`.
@frozen
package enum ScrollGestureSource: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case native = 0
  case explicitFallback = 1
  case implicitFallback = 2
}

/// Pure `SerenaCore.StateMachine` unifying native OS gesture phases, fallback trackpad inertia,
/// OS momentum boundary bounce handoff, discrete wheel springs, and programmatic scroll snaps.
package enum ScrollInteractionMachine: StateMachine {
  package static let inactivityReleaseTimeout = 0.045
  package static let explicitWatchdogTimeout = 0.350
  package static let nativeDeadmanTimeout = 10.0
  package static let osMomentumIdleTimeout = 0.5
  package static let scrollableAxisThreshold = 0.5
  package static let positionEpsilon = 0.05
  package static let velocityEpsilon = 0.5
  package static let discreteWheelSpring = Spring(duration: 0.14, bounce: 0.0)

  package enum Phase: BitwiseCopyable, Sendable, Equatable {
    case idle
    case mayBegin(
      source: ScrollGestureSource,
      enteredDrag: Bool,
      lastEventTimestamp: Double,
      attempt: Attempt
    )
    case dragging(
      source: ScrollGestureSource,
      enteredDrag: Bool,
      lastEventTimestamp: Double,
      attempt: Attempt
    )
    case osMomentum(
      lastEventTimestamp: Double,
      velocity: SIMD2<Double>,
      hasVelocity: Bool,
      attempt: Attempt
    )
    case suppressingOSMomentum(lastEventTimestamp: Double, attempt: Attempt)
    case springAnimation(target: ScrollSpringTarget, attempt: Attempt)
    case inertial(attempt: Attempt)
  }

  package struct PhysicsSnapshot: BitwiseCopyable, Sendable, Equatable {
    package var offset: SIMD2<Double>
    package var velocity: SIMD2<Double>
    package var maxOffset: SIMD2<Double>
    package var axisLock: ScrollAxisLock
    package var isCurrentlyDragging: Bool
    package var isAnimating: Bool
    package var isOverscrolled: Bool
    package var bounceSpring: Spring

    package init(
      offset: SIMD2<Double>,
      velocity: SIMD2<Double>,
      maxOffset: SIMD2<Double>,
      axisLock: ScrollAxisLock,
      isCurrentlyDragging: Bool,
      isAnimating: Bool,
      isOverscrolled: Bool,
      bounceSpring: Spring = .scrollBounce
    ) {
      self.offset = offset
      self.velocity = velocity
      self.maxOffset = maxOffset
      self.axisLock = axisLock
      self.isCurrentlyDragging = isCurrentlyDragging
      self.isAnimating = isAnimating
      self.isOverscrolled = isOverscrolled
      self.bounceSpring = bounceSpring
    }

    internal init(physics: ScrollPhysics) {
      self.init(
        offset: physics.offset,
        velocity: physics.velocity,
        maxOffset: physics.maxOffset,
        axisLock: physics.axisLock,
        isCurrentlyDragging: physics.isCurrentlyDragging,
        isAnimating: physics.isAnimating,
        isOverscrolled: physics.isOverscrolled,
        bounceSpring: physics.bounceSpring
      )
    }
  }

  package struct State: BitwiseCopyable, Sendable, Equatable {
    package var phase: Phase = .idle
    package var pendingEndTimestamp: Double? = nil
    internal var velocityRing = ScrollVelocityRing()

    /// Accepted input watermark survives release, settling, and programmatic scrolls.
    internal var lastEventTimestamp: Double?

    package init(phase: Phase = .idle, pendingEndTimestamp: Double? = nil) {
      self.phase = phase
      self.pendingEndTimestamp = pendingEndTimestamp
      switch phase {
      case .mayBegin(_, _, let timestamp, _), .dragging(_, _, let timestamp, _),
        .osMomentum(let timestamp, _, _, _), .suppressingOSMomentum(let timestamp, _):
        lastEventTimestamp = timestamp
      case .idle, .springAnimation, .inertial:
        lastEventTimestamp = nil
      }
    }

    internal mutating func beginInertia(attempt: Attempt) {
      phase = .inertial(attempt: attempt)
      pendingEndTimestamp = nil
      velocityRing.reset()
    }

    package var isGestureActive: Bool {
      switch phase {
      case .mayBegin, .dragging: true
      case .idle, .osMomentum, .suppressingOSMomentum, .springAnimation, .inertial: false
      }
    }

    package var gestureSource: ScrollGestureSource? {
      switch phase {
      case .mayBegin(let s, _, _, _), .dragging(let s, _, _, _): s
      case .osMomentum, .suppressingOSMomentum: .native
      case .idle, .springAnimation, .inertial: nil
      }
    }

    package var hasNativePhases: Bool {
      gestureSource == .native
    }

    package var isOSMomentumActive: Bool {
      if case .osMomentum = phase { return true }
      return false
    }

    package var isSuppressingOSMomentum: Bool {
      if case .suppressingOSMomentum = phase { return true }
      return false
    }

    package var springTarget: ScrollSpringTarget? {
      if case .springAnimation(let target, _) = phase { return target }
      return nil
    }

    package func needsGestureFrameTick(isPhysicsDragging: Bool) -> Bool {
      switch phase {
      case .mayBegin(.implicitFallback, _, _, _), .dragging(.implicitFallback, _, _, _),
        .osMomentum:
        return true
      case .mayBegin(.explicitFallback, _, _, _), .dragging(.explicitFallback, _, _, _):
        return isPhysicsDragging
      case .idle, .mayBegin(.native, _, _, _), .dragging(.native, _, _, _),
        .suppressingOSMomentum, .springAnimation, .inertial:
        return false
      }
    }
  }

  package enum Event: Sendable, Equatable {
    case gesture(
      delta: SIMD2<Double>,
      phase: ScrollGesturePhase,
      momentumPhase: ScrollGestureMomentumPhase,
      isPrecise: Bool,
      hasNativePhases: Bool,
      hasAttachedSurface: Bool,
      timestamp: Double,
      physics: PhysicsSnapshot
    )
    case setOffset(target: SIMD2<Double>, animated: Bool, physics: PhysicsSnapshot)
    case applySnap(target: SIMD2<Double>, physics: PhysicsSnapshot)
    case immediateScroll(delta: SIMD2<Double>, velocity: SIMD2<Double>)
    case fling(velocity: SIMD2<Double>)
    case tickInactivity(now: Double, physics: PhysicsSnapshot)
    case translateSpring(by: SIMD2<Double>)
    case arrestMomentum(timestamp: Double)
    case indicatorPage(timestamp: Double, target: SIMD2<Double>)
    case clearPendingEndTimestamp
    case springSettled
    case physicsSettled
    case reset
  }

  package enum Effect: Sendable, Equatable {
    case beginDrag
    case drag(SIMD2<Double>)
    case discreteStep(SIMD2<Double>)
    case endDrag(velocity: SIMD2<Double>)
    case fling(velocity: SIMD2<Double>)
    case setOffset(SIMD2<Double>, clearVelocity: Bool)
    case markScrollBarActive(timestamp: Double?)
    case notifyScrollBarSettled(timestamp: Double)
    case markChanged
    case waitForInactivity
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .gesture(
      let delta, let phase, let momentumPhase, let isPrecise,
      let hasNativePhases, let hasAttachedSurface, let timestamp, let physics
    ):
      let previous = state.phase
      let effects = stepGesture(
        state: &state, sequence: &sequence, delta: delta, phase: phase,
        momentumPhase: momentumPhase, isPrecise: isPrecise, hasNativePhases: hasNativePhases,
        hasAttachedSurface: hasAttachedSurface, timestamp: timestamp, physics: physics
      )
      // Silent transitions (touch-down or suppressed deltas) still consume input.
      if !effects.isEmpty || state.phase != previous { state.lastEventTimestamp = timestamp }
      return effects
    case .setOffset(let target, let animated, let physics):
      return stepProgrammaticOffset(
        state: &state, sequence: &sequence, target: target, animated: animated, physics: physics
      )
    case .applySnap(let target, let physics):
      return stepProgrammaticSnap(
        state: &state, sequence: &sequence, target: target, physics: physics
      )
    case .immediateScroll(let delta, let velocity):
      return stepImmediateScroll(
        state: &state, sequence: &sequence, delta: delta, velocity: velocity
      )
    case .fling(let velocity):
      state.beginInertia(attempt: sequence.next())
      return .two(.fling(velocity: velocity), .markChanged)
    case .tickInactivity(let now, let physics):
      return stepTickInactivity(state: &state, sequence: &sequence, now: now, physics: physics)
    case .translateSpring(let delta):
      if case .springAnimation(var animation, let attempt) = state.phase {
        let target = animation.target + delta
        guard target.x.isFinite && target.y.isFinite else { return .none }
        animation.target = target
        state.phase = .springAnimation(target: animation, attempt: attempt)
      }
      return .none
    case .arrestMomentum(let timestamp):
      // Fence queued native momentum after catching a coasting thumb.
      state.velocityRing.reset()
      state.lastEventTimestamp = max(timestamp, state.lastEventTimestamp ?? timestamp)
      state.phase = .suppressingOSMomentum(lastEventTimestamp: timestamp, attempt: sequence.next())
      state.pendingEndTimestamp = nil
      return .one(.endDrag(velocity: .zero))
    case .indicatorPage(let timestamp, let target):
      // Retarget while preserving the velocity of a held track's previous step.
      state.phase = .springAnimation(
        target: ScrollSpringTarget(target: target, spring: discreteWheelSpring),
        attempt: sequence.next())
      state.pendingEndTimestamp = timestamp
      return .one(.markChanged)
    case .clearPendingEndTimestamp:
      state.pendingEndTimestamp = nil
      return .none
    case .springSettled:
      guard case .springAnimation = state.phase else { return .none }
      state.phase = .idle
      state.pendingEndTimestamp = nil
      return .none
    case .physicsSettled:
      if case .inertial = state.phase { state.phase = .idle }
      return .none
    case .reset:
      state = State()
      return .none
    }
  }
}
