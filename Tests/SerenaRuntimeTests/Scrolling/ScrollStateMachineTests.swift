import SerenaCore
import SerenaMotion
import SerenaRuntime
import Testing

@Suite("ScrollInteractionMachine & ScrollBarFadeMachine Unit Tests")
struct ScrollStateMachineTests {
  static func samplePhysics(
    offset: SIMD2<Double> = .zero,
    velocity: SIMD2<Double> = .zero,
    maxOffset: SIMD2<Double> = SIMD2(0, 600),
    axisLock: ScrollAxisLock = .vertical,
    dragging: Bool = false,
    animating: Bool = false,
    overscrolled: Bool = false
  ) -> ScrollInteractionMachine.PhysicsSnapshot {
    ScrollInteractionMachine.PhysicsSnapshot(
      offset: offset, velocity: velocity, maxOffset: maxOffset, axisLock: axisLock,
      isCurrentlyDragging: dragging, isAnimating: animating, isOverscrolled: overscrolled
    )
  }

  @Test("Overlay appears at full opacity, holds after scrolling, then fades out")
  func scrollBarFadeLifecycle() {
    var runner = StateMachineRunner<ScrollBarFadeMachine>(initialState: .init())
    #expect(runner.state.overlayState == nil)
    runner.send(.activity(timestamp: 1, fallbackTimestamp: 1))
    #expect(runner.state.phase == .visible)
    #expect(runner.state.opacity == 1)
    #expect(runner.state.needsAnimationTick)
    runner.send(.tick(now: 1.01, isScrollActive: true))
    #expect(!runner.state.needsAnimationTick)

    runner.send(.settled(timestamp: 1.1, isScrollActive: false))
    runner.send(.tick(now: 1.59, isScrollActive: false))
    #expect(runner.state.phase == .holding)
    #expect(runner.state.opacity == 1)
    runner.send(.tick(now: 1.725, isScrollActive: false))
    #expect(runner.state.phase == .fadingOut)
    #expect(abs(runner.state.opacity - 0.5) < 0.001)

    // A fresh wheel sample interrupts a fade and restarts the hold.
    runner.send(.activity(timestamp: 1.75, fallbackTimestamp: 1.75))
    #expect(runner.state.opacity == 1)
    runner.send(.tick(now: 2.2, isScrollActive: false))
    #expect(runner.state.phase == .holding)
    let hideEffects = runner.send(.tick(now: 2.5, isScrollActive: false))
    #expect(runner.state.phase == .hidden)
    #expect(runner.state.opacity == 0)
    #expect(hideEffects == .one(.becameHidden))
  }

  @Test("A programmatic offset starts its hold on the first frame after idle")
  func scrollBarDeferredSync() {
    var runner = StateMachineRunner<ScrollBarFadeMachine>(initialState: .init())
    runner.send(.activity(timestamp: nil, fallbackTimestamp: 0))
    runner.send(.tick(now: 100, isScrollActive: false))
    #expect(runner.state.phase == .holding)
    #expect(runner.state.lastActiveTimestamp == 100)
    #expect(runner.state.opacity == 1)
    runner.send(.tick(now: 100.75, isScrollActive: false))
    #expect(runner.state.isHidden)
  }

  @Test("ScrollInteractionMachine native drag -> overscroll release suppresses OS momentum")
  func nativeDragOverscrollSuppression() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    #expect(runner.state.phase == .idle)

    let mayEffects = runner.send(
      .gesture(
        delta: .zero, phase: .mayBegin, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.0,
        physics: Self.samplePhysics(animating: true)
      )
    )
    if case .mayBegin(.native, _, _, _) = runner.state.phase {
    } else {
      Issue.record("Expected .mayBegin(.native), got \(runner.state.phase)")
    }
    var sawEndDrag = false
    mayEffects.forEachEffect { if case .endDrag = $0 { sawEndDrag = true } }
    #expect(sawEndDrag)

    _ = runner.send(
      .gesture(
        delta: SIMD2(0, -25), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.016,
        physics: Self.samplePhysics()
      )
    )
    #expect(runner.state.isGestureActive)
    #expect(runner.state.hasNativePhases)

    // Ending while overscrolled enters .suppressingOSMomentum so OS momentum does not fight bounce.
    _ = runner.send(
      .gesture(
        delta: .zero, phase: .ended, momentumPhase: .none, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.032,
        physics: Self.samplePhysics(offset: SIMD2(0, -20), dragging: true, overscrolled: true)
      )
    )
    #expect(runner.state.isSuppressingOSMomentum)
    #expect(runner.state.pendingEndTimestamp == 1.032)

    // Incoming OS momentum while suppressed emits zero effects.
    let suppressed = runner.send(
      .gesture(
        delta: SIMD2(0, -15), phase: .momentum, momentumPhase: .changed, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.048,
        physics: Self.samplePhysics(offset: SIMD2(0, -18), animating: true, overscrolled: true)
      )
    )
    #expect(suppressed.isEmpty)

    // OS momentum ended clears suppression cleanly.
    _ = runner.send(
      .gesture(
        delta: .zero, phase: .momentum, momentumPhase: .ended, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 1.080,
        physics: Self.samplePhysics()
      )
    )
    #expect(runner.state.phase == .idle)
  }

  @Test("ScrollInteractionMachine native OS momentum glides then hands off boundary bounce")
  func nativeOSMomentumAndBoundaryHandoff() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    let glide = runner.send(
      .gesture(
        delta: SIMD2(0, 40), phase: .momentum, momentumPhase: .began, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 2.0,
        physics: Self.samplePhysics(offset: SIMD2(0, 500), maxOffset: SIMD2(0, 600))
      )
    )
    #expect(runner.state.isOSMomentumActive)
    var sawSetOffset = false
    glide.forEachEffect {
      if case .setOffset(let p, true) = $0 { sawSetOffset = (p == SIMD2(0, 540)) }
    }
    #expect(sawSetOffset)

    // Crossing maxOffset (600) launches fling and transitions to .suppressingOSMomentum.
    let bounce = runner.send(
      .gesture(
        delta: SIMD2(0, 80), phase: .momentum, momentumPhase: .changed, isPrecise: true,
        hasNativePhases: true, hasAttachedSurface: true, timestamp: 2.016,
        physics: Self.samplePhysics(offset: SIMD2(0, 540), maxOffset: SIMD2(0, 600))
      )
    )
    #expect(runner.state.isSuppressingOSMomentum)
    var sawFling = false
    bounce.forEachEffect {
      if case .fling(let v) = $0 { sawFling = v.y > 0.0 }
    }
    #expect(sawFling)
  }

  @Test("ScrollInteractionMachine implicit fallback releases after 45 ms inactivity timeout")
  func implicitFallbackInactivityRelease() {
    var runner = StateMachineRunner<ScrollInteractionMachine>(initialState: .init())
    _ = runner.send(
      .gesture(
        delta: SIMD2(0, 30), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: false, hasAttachedSurface: false, timestamp: 5.0,
        physics: Self.samplePhysics()
      )
    )
    _ = runner.send(
      .gesture(
        delta: SIMD2(0, 30), phase: .changed, momentumPhase: .none, isPrecise: true,
        hasNativePhases: false, hasAttachedSurface: false, timestamp: 5.016,
        physics: Self.samplePhysics(offset: SIMD2(0, 30), dragging: true)
      )
    )
    #expect(runner.state.gestureSource == .implicitFallback)

    // Before 45 ms: waits for inactivity.
    let waitEffects = runner.send(
      .tickInactivity(now: 5.040, physics: Self.samplePhysics(offset: SIMD2(0, 60), dragging: true))
    )
    #expect(waitEffects == .one(.waitForInactivity))

    // At >= 45 ms: computes release velocity and transitions to .inertial.
    let releaseEffects = runner.send(
      .tickInactivity(now: 5.070, physics: Self.samplePhysics(offset: SIMD2(0, 60), dragging: true))
    )
    var releaseVelY = 0.0
    releaseEffects.forEachEffect {
      if case .endDrag(let v) = $0 { releaseVelY = v.y }
    }
    #expect(releaseVelY > 1_000.0)
    if case .inertial = runner.state.phase {
    } else {
      Issue.record("Expected .inertial after inactivity release, got \(runner.state.phase)")
    }
  }
}
