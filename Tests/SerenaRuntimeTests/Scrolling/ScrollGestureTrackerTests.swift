import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@Suite("SerenaRuntime ScrollGestureTracker Physics")
struct ScrollGestureTrackerTests {
  init() { ensureTestGPUBackendRegistered() }

  internal static func makeScrollSession(
    contentHeight: Double = 4_000.0,
    viewportHeight: Float = 400.0,
    showsIndicators: Bool = false
  ) async -> (AppSession, RenderPipeline) {
    let session = await AppSession.start(
      width: 240, height: Int(viewportHeight), clearColor: .black)
    let pipeline = await session.pipeline
    var scroller = NodeDescriptor(
      id: 1,
      key: "scroller",
      role: "scrollview",
      style: CompactStyle(direction: .column, width: .points(240), height: .points(viewportHeight)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      scrollShowsIndicators: showsIndicators,
      scrollContentSizeOverride: SIMD2(240.0, contentHeight)
    )
    scroller.scrollIndicatorStyle = ScrollIndicatorStyle().resolving(isDark: true)
    await session.commit(root: scroller, viewport: SIMD2(240, viewportHeight), at: 0.0)
    _ = try? await pipeline.renderFrame(at: 0.0)
    return (session, pipeline)
  }

  @Test("Fast flick launches DecayCurve.normal coasting, and .began arrests momentum immediately")
  func fastFlickCoastsMonotonicallyAndBeganArrests() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 6_000.0, viewportHeight: 400.0)

    // Idle .began does not mark unnecessary redraw.
    let idleBegan = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    #expect(!idleBegan)

    // 4 rapid ticks at 120 Hz (+24 pt every 8.33 ms ≈ 2,880 pt/s).
    for i in 1...4 {
      let ts = 0.100 + Double(i) / 120.0
      let changed = await pipeline.handleScrollGesture(
        nodeID: 1, delta: SIMD2(0, 24.0), phase: .changed, isPrecise: true, timestamp: ts
      )
      #expect(changed)
    }
    let offsetAtRelease = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(abs(offsetAtRelease - 96.0) < 0.01)

    let ended = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.140
    )
    #expect(ended)
    #expect(await pipeline.hasActiveAnimations)

    // Coast for 30 frames: offset must advance monotonically.
    var prevY = offsetAtRelease
    for frame in 1...30 {
      _ = try await pipeline.renderFrame(at: 0.140 + Double(frame) / 120.0)
      let currentY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
      #expect(currentY > prevY)
      prevY = currentY
    }
    #expect(prevY > offsetAtRelease + 300.0)

    // Two-finger touch-down (.began) arrests coasting immediately.
    let arrested = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.400
    )
    #expect(arrested)
    let frozenY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    _ = try await pipeline.renderFrame(at: 0.450)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - frozenY) < 1e-6)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Pause >= 55 ms before .ended yields zero velocity (no ghost fling)")
  func pauseBeforeLiftYieldsZeroVelocity() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)

    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 30.0), phase: .changed, isPrecise: true, timestamp: 0.108
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 30.0), phase: .changed, isPrecise: true, timestamp: 0.116
    )
    // Hold fingers still for 60 ms (> 55 ms pause cutoff) before lifting.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.176
    )

    let atRelease = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(abs(atRelease - 60.0) < 0.01)
    #expect(!(await pipeline.hasActiveAnimations))

    _ = try await pipeline.renderFrame(at: 0.250)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 60.0) < 1e-6)
  }

  @Test("Rubber-band holds during drag and bounces cleanly to 0 without outward jump on .ended")
  func rubberBandHoldAndBounceBack() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)

    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -40.0), phase: .changed, isPrecise: true, timestamp: 0.108
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -40.0), phase: .changed, isPrecise: true, timestamp: 0.116
    )

    let stretchedY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(stretchedY < -10.0 && stretchedY > -80.0)

    // While fingers remain down, render frames keep the rubber-band stretched.
    _ = try await pipeline.renderFrame(at: 0.150)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - stretchedY) < 1e-6)

    // Release immediately while dragging further outward: must spring straight back to 0.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.158
    )
    #expect(await pipeline.hasActiveAnimations)

    var prevY = stretchedY
    for frame in 1...180 {
      _ = try await pipeline.renderFrame(at: 0.158 + Double(frame) / 120.0)
      let currentY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
      #expect(currentY >= prevY - 1e-6)
      #expect(currentY <= 1e-6)
      prevY = currentY
      if !(await pipeline.hasActiveAnimations) { break }
    }
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 99.0)) < 0.05)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Fallback 45 ms inactivity release launches momentum for non-finger precise devices")
  func fallbackInactivityTimeoutLaunchesMomentum() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 6_000.0, viewportHeight: 400.0)

    // Precise .changed events with NO .began or .ended (e.g. Magic Mouse / Linux).
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .changed, isPrecise: true, timestamp: 0.100
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .changed, isPrecise: true, timestamp: 0.110
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .changed, isPrecise: true, timestamp: 0.120
    )
    #expect(await pipeline.hasActiveAnimations)

    // Before 45 ms elapsed, gesture stays dragging at exact offset 60.0.
    _ = try await pipeline.renderFrame(at: 0.150)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 60.0) < 1e-6)
    #expect(await pipeline.hasActiveAnimations)

    // Past 45 ms (even on a 60 Hz 58 ms frame gap > 55 ms), timeout fires and launches coasting!
    _ = try await pipeline.renderFrame(at: 0.178)
    let afterTimeoutY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(afterTimeoutY > 65.0)
    #expect(await pipeline.hasActiveAnimations)

    for frame in 1...720 {
      _ = try await pipeline.renderFrame(at: 0.178 + Double(frame) / 120.0)
      if !(await pipeline.hasActiveAnimations) { break }
    }
    let finalY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(finalY > 400.0)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("High-speed coast into top and bottom boundaries bounces cleanly and settles at edge")
  func highSpeedCoastBoundaryBounceAndDiscreteWheel() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 800.0, viewportHeight: 400.0)

    // Flick hard downward into bottom edge (maxOffset = 400.0).
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    for i in 1...4 {
      _ = await pipeline.handleScrollGesture(
        nodeID: 1, delta: SIMD2(0, 50.0), phase: .changed, isPrecise: true,
        timestamp: 0.100 + Double(i) * 0.008
      )
    }
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.136
    )

    var peakBottomOvershoot = 0.0
    for frame in 1...480 {
      _ = try await pipeline.renderFrame(at: 0.136 + Double(frame) / 120.0)
      let y = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
      peakBottomOvershoot = max(peakBottomOvershoot, y - 400.0)
      if !(await pipeline.hasActiveAnimations) { break }
    }
    #expect(peakBottomOvershoot > 10.0)
    #expect(peakBottomOvershoot < 400.0 * 0.28)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 400.0) < 0.05)

    // Discrete notched wheel steps immediately with zero velocity.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -32.0), phase: .discrete, isPrecise: false, timestamp: 5.0
    )
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 368.0) < 0.05)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Idle-wake dt clamping prevents 10-second teleportation on first post-release coast frame")
  func idleWakeDTClampPreventsTeleport() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 8_000.0, viewportHeight: 400.0)

    // Render at t = 0.0, then remain idle for 10 full seconds.
    _ = try await pipeline.renderFrame(at: 0.0)

    // Wake with a fast flick at t = 10.000 -> 10.008 -> .ended at 10.016.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 10.000
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 15.0), phase: .changed, isPrecise: true, timestamp: 10.000
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 15.0), phase: .changed, isPrecise: true, timestamp: 10.008
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 10.016
    )

    // First post-release frame 8 ms later (raw dt = 10.024 s!) must only step ~0.008 s (~15 pt).
    _ = try await pipeline.renderFrame(at: 10.024)
    let afterFirstFrameY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(afterFirstFrameY > 38.0 && afterFirstFrameY < 60.0)
    #expect(await pipeline.hasActiveAnimations)
  }

  @Test("Explicit-phase 350 ms watchdog auto-releases dropped FINGER_UP and bounces overscroll")
  func explicitPhaseWatchdogRecoversDroppedFingerUp() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)

    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -60.0), phase: .changed, isPrecise: true, timestamp: 0.110
    )
    let stretchedY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(stretchedY < -15.0)
    #expect(await pipeline.hasActiveAnimations)

    // Before 350 ms, rubber-band stays held.
    _ = try await pipeline.renderFrame(at: 0.400)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - stretchedY) < 1e-6)

    // Past 350 ms (no .ended ever arrives), watchdog releases and bounces cleanly back to 0.
    for frame in 1...180 {
      _ = try await pipeline.renderFrame(at: 0.460 + Double(frame) / 120.0)
      if !(await pipeline.hasActiveAnimations) { break }
    }
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 99.0)) < 0.05)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Timestamp 0.0 samples and unbiased 2-sample/4-sample velocity match exact 1,875 pt/s")
  func zeroTimestampAndUnbiasedConstantSpeedVelocity() async throws {
    // 1. 2-sample flick starting at timestamp == 0.0 (15 pt / 0.008 s = 1,875 pt/s).
    let (_, pipeline2) = await Self.makeScrollSession(contentHeight: 8_000.0, viewportHeight: 400.0)
    _ = await pipeline2.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.0
    )
    _ = await pipeline2.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 15.0), phase: .changed, isPrecise: true, timestamp: 0.0
    )
    _ = await pipeline2.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 15.0), phase: .changed, isPrecise: true, timestamp: 0.008
    )
    _ = await pipeline2.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.016
    )
    let start2 = await pipeline2.scrollOffset(for: 1)?.y ?? 0.0
    _ = try await pipeline2.renderFrame(at: 0.024)
    let step2 = (await pipeline2.scrollOffset(for: 1)?.y ?? 0.0) - start2
    let expectedStep = DecayCurve.normal.sample(
      from: 0.0, initialVelocity: 1_875.0, elapsed: 0.008
    ).value
    #expect(abs(step2 - expectedStep) <= expectedStep * 0.05)

    // 2. 4-sample constant-speed flick (15 pt every 0.008 s -> exact 1,875 pt/s).
    let (_, pipeline4) = await Self.makeScrollSession(contentHeight: 8_000.0, viewportHeight: 400.0)
    _ = await pipeline4.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 1.000
    )
    for i in 0..<4 {
      _ = await pipeline4.handleScrollGesture(
        nodeID: 1, delta: SIMD2(0, 15.0), phase: .changed, isPrecise: true,
        timestamp: 1.000 + Double(i) * 0.008
      )
    }
    _ = await pipeline4.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 1.024
    )
    let start4 = await pipeline4.scrollOffset(for: 1)?.y ?? 0.0
    _ = try await pipeline4.renderFrame(at: 1.032)
    let step4 = (await pipeline4.scrollOffset(for: 1)?.y ?? 0.0) - start4
    #expect(abs(step4 - expectedStep) <= expectedStep * 0.05)
  }

  @Test("2-finger tap with zero wheel deltas never locks dragging or wakes animation loop")
  func twoFingerTapWithZeroWheelDoesNotLockDragging() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)

    let beganChanged = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.500
    )
    #expect(!beganChanged)
    #expect(!(await pipeline.hasActiveAnimations))

    let snapshot = await pipeline.virtualScrollSyncSnapshot(for: [1])
    #expect(snapshot.first?.isActive == false)

    let endedChanged = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.540
    )
    #expect(!endedChanged)
    #expect(!(await pipeline.hasActiveAnimations))
  }
}
