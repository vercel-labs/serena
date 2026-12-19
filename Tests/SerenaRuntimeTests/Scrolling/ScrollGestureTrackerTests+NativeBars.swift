import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import Testing

extension ScrollGestureTrackerTests {
  @Test("2-finger .mayBegin catches coasting on a dime and catches mid-air overscroll bounce")
  func nativeMayBeginCatchesCoastAndMidAirBounce() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)

    // 1. Coasting list receives .mayBegin -> velocity zeroes immediately and offset freezes.
    await pipeline.fling(nodeID: 1, velocity: SIMD2(0, 2_400.0))
    _ = try await pipeline.renderFrame(at: 0.05)
    let caught = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true, hasNativePhases: true,
      timestamp: 0.06
    )
    #expect(caught)
    let frozenY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(frozenY > 20.0)
    _ = try await pipeline.renderFrame(at: 0.16)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - frozenY) < 1e-6)
    #expect(!(await pipeline.hasActiveAnimations))

    // 2. Mid-air overscroll bounce receives .mayBegin -> catches smoothly without snap!
    await pipeline.setScrollOffset(for: 1, offset: .zero, animated: false)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -100.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.20
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true,
      hasNativePhases: true, timestamp: 0.22
    )
    _ = try await pipeline.renderFrame(at: 0.26)
    let midAirY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(midAirY < -5.0)
    let caughtBounce = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true,
      hasNativePhases: true, timestamp: 0.27
    )
    #expect(caughtBounce)
    _ = try await pipeline.renderFrame(at: 0.40)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - midAirY) < 1e-6)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test(
    "Native .ended with no OS momentum stops dead (zero ghost inertia); fallback sharp decel zeroes"
  )
  func nativeZeroGhostInertiaAndFallbackSharpDecelStop() async throws {
    let (_, nativePipe) = await Self.makeScrollSession(
      contentHeight: 4_000.0, viewportHeight: 400.0)
    _ = await nativePipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true,
      hasNativePhases: true, timestamp: 0.100
    )
    _ = await nativePipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 24.0), phase: .began, isPrecise: true,
      hasNativePhases: true, timestamp: 0.108
    )
    _ = await nativePipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 24.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.116
    )
    _ = await nativePipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true,
      hasNativePhases: true, timestamp: 0.124
    )
    let stopY = await nativePipe.scrollOffset(for: 1)?.y ?? 0.0
    #expect(abs(stopY - 48.0) < 0.01)
    #expect(!(await nativePipe.hasActiveAnimations))
    _ = try await nativePipe.renderFrame(at: 0.300)
    #expect(abs((await nativePipe.scrollOffset(for: 1)?.y ?? 0.0) - 48.0) < 1e-6)

    // Mode B fallback: sharp slowdown (< 25% peak speed & < 120 pt/s) zeroes release velocity.
    let (_, fallbackPipe) = await Self.makeScrollSession(
      contentHeight: 4_000.0, viewportHeight: 400.0)
    _ = await fallbackPipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true, timestamp: 0.100
    )
    _ = await fallbackPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 32.0), phase: .changed, isPrecise: true, timestamp: 0.108
    )
    _ = await fallbackPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 32.0), phase: .changed, isPrecise: true, timestamp: 0.116
    )
    _ = await fallbackPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 0.4), phase: .changed, isPrecise: true, timestamp: 0.124
    )
    _ = await fallbackPipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.130
    )
    #expect(!(await fallbackPipe.hasActiveAnimations))
    _ = try await fallbackPipe.renderFrame(at: 0.250)
    #expect(abs((await fallbackPipe.scrollOffset(for: 1)?.y ?? 0.0) - 64.4) < 0.01)
  }

  @Test("Native macOS momentum glides 1:1 in bounds and bounces elastically on boundary crossing")
  func nativeMomentumGlidesAndBouncesAtBoundary() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 800.0, viewportHeight: 400.0)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 340), animated: false)

    // In-bounds OS momentum ticks apply 1:1 exact deltas.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.200
    )
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 360.0) < 1e-5)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 0.208
    )
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 380.0) < 1e-5)

    // Crossing maxOffset (400) launches Spring.scrollBounce and suppresses flat OS ticks.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 28.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 0.216
    )
    #expect(await pipeline.hasActiveAnimations)
    let suppressed = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 50.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 0.224
    )
    #expect(!suppressed)

    var peakOvershoot = 0.0
    for frame in 1...180 {
      _ = try await pipeline.renderFrame(at: 0.216 + Double(frame) / 120.0)
      let y = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
      peakOvershoot = max(peakOvershoot, y - 400.0)
      if !(await pipeline.hasActiveAnimations) { break }
    }
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .momentum, momentumPhase: .ended,
      isPrecise: true, hasNativePhases: true, timestamp: 1.80
    )
    #expect(peakOvershoot > 8.0 && peakOvershoot < 400.0 * 0.28)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - 400.0) < 0.05)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Holding native overscroll stationary for >1s stays stretched at 0% CPU until .ended")
  func holdingNativeOverscrollStationaryNeverBouncesPrematurely() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true,
      hasNativePhases: true, timestamp: 0.100
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -80.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.108
    )
    let heldY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(heldY < -20.0)
    #expect(!(await pipeline.hasActiveAnimations))

    // Hold stationary for 1.5 full seconds with zero events: must stay rock-solid at heldY!
    _ = try await pipeline.renderFrame(at: 1.608)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - heldY) < 1e-6)
    #expect(!(await pipeline.hasActiveAnimations))

    // Real finger lift (.ended) immediately springs smoothly back to 0.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true,
      hasNativePhases: true, timestamp: 1.620
    )
    #expect(await pipeline.hasActiveAnimations)
    for frame in 1...180 {
      _ = try await pipeline.renderFrame(at: 1.620 + Double(frame) / 120.0)
      if !(await pipeline.hasActiveAnimations) { break }
    }
    #expect(abs(await pipeline.scrollOffset(for: 1)?.y ?? 99.0) < 0.05)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Overlay scrollbar thumb scrunches vertically & horizontally at overscroll edges")
  func overlayScrollBarScrunchMath() throws {
    let container = LayoutRect(x: 0, y: 0, width: 240, height: 400)
    let content = SIMD2<Double>(240.0, 2_000.0)
    let maxY = 1_600.0

    let topBase = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: content, offset: .zero,
        axis: .vertical, axisLock: .vertical
      )
    )
    let topScrunched = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: content, offset: SIMD2(0, -30.0),
        axis: .vertical, axisLock: .vertical
      )
    )
    #expect(abs(topBase.y - 3.0) < 1e-4 && abs(topScrunched.y - 3.0) < 1e-4)
    #expect(topScrunched.height < topBase.height - 5.0 && topScrunched.height >= 26.0)

    let botBase = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: content, offset: SIMD2(0, maxY),
        axis: .vertical, axisLock: .vertical
      )
    )
    let botScrunched = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: content, offset: SIMD2(0, maxY + 30.0),
        axis: .vertical, axisLock: .vertical
      )
    )
    #expect(abs(botBase.height - topBase.height) < 1e-4)
    #expect(abs(botScrunched.height - topScrunched.height) < 1e-4)
    #expect(abs((botBase.y + botBase.height) - 397.0) < 1e-4)
    #expect(abs((botScrunched.y + botScrunched.height) - 397.0) < 1e-4)

    // Horizontal scrunch symmetry and axis-lock filtering.
    let hBase = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: SIMD2(1_200.0, 400.0), offset: .zero,
        axis: .horizontal, axisLock: .horizontal
      )
    )
    let hScrunched = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: SIMD2(1_200.0, 400.0), offset: SIMD2(-30.0, 0),
        axis: .horizontal, axisLock: .horizontal
      )
    )
    #expect(abs(hBase.x - 3.0) < 1e-4 && abs(hScrunched.x - 3.0) < 1e-4)
    #expect(hScrunched.width < hBase.width - 5.0)
    #expect(
      RenderPipeline.computeScrollBarThumb(
        containerRect: container, contentSize: content, offset: .zero,
        axis: .horizontal, axisLock: .vertical
      ) == nil
    )
  }

  @Test("Overlay scrollbar appears immediately, holds for 0.50s and fades over 0.25s")
  func overlayScrollBarAutoFadeLifecycle() async throws {
    let (_, pipeline) = await Self.makeScrollSession(
      contentHeight: 2_000.0, viewportHeight: 400.0, showsIndicators: true
    )
    #expect(await pipeline.scrollBarOverlayState(for: 1) == nil)
    #expect(!(await pipeline.hasActiveAnimations))

    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 40.0), phase: .discrete, isPrecise: false, timestamp: 1.00
    )
    #expect(await pipeline.hasActiveAnimations)

    _ = try await pipeline.renderFrame(at: 1.04)
    let holdStartBar = try #require(await pipeline.scrollBarOverlayState(for: 1))
    #expect(holdStartBar.phase == .holding && abs(holdStartBar.opacity - 1.0) < 1e-4)
    let pillPx = await pipeline.framebuffer().pixel(x: 233, y: 15)
    #expect(pillPx.r > 20 && pillPx.b > 20)

    _ = try await pipeline.renderFrame(at: 1.49)
    #expect(await pipeline.scrollBarOverlayState(for: 1)?.opacity == 1.0)

    _ = try await pipeline.renderFrame(at: 1.625)
    let fadeOutBar = try #require(await pipeline.scrollBarOverlayState(for: 1))
    #expect(fadeOutBar.phase == .fadingOut && abs(fadeOutBar.opacity - 0.5) < 0.001)

    _ = try await pipeline.renderFrame(at: 1.75)
    #expect(await pipeline.scrollBarOverlayState(for: 1) == nil)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Non-scrollable container stays clamped at 0 with automatic elasticity and no scrollbar")
  func nonScrollableContainerClampsAndHidesScrollBar() async throws {
    let (_, pipeline) = await Self.makeScrollSession(
      contentHeight: 300.0, viewportHeight: 400.0, showsIndicators: true
    )
    let showed = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true,
      hasNativePhases: true, timestamp: 0.10
    )
    #expect(!showed)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -80.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.11
    )
    #expect(await pipeline.scrollOffset(for: 1) == .zero)
    #expect(await pipeline.scrollBarOverlayState(for: 1) == nil)
    #expect(!(await pipeline.hasActiveAnimations))
  }
}

extension ScrollGestureTrackerTests {
  @Test("Buffered .momentum after .mayBegin never releases caught mid-air bounce (Blocker 1)")
  func bufferedMomentumAfterMayBeginNeverReleasesCaughtBounce() async throws {
    let (_, pipeline) = await Self.makeScrollSession(contentHeight: 4_000.0, viewportHeight: 400.0)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -100.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.10
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true,
      hasNativePhases: true, timestamp: 0.11
    )
    _ = try await pipeline.renderFrame(at: 0.15)
    let midAirY = await pipeline.scrollOffset(for: 1)?.y ?? 0.0
    #expect(midAirY < -5.0)

    // 2-finger touch-down catches bounce; buffered OS momentum ticks must be ignored.
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true,
      hasNativePhases: true, timestamp: 0.16
    )
    let ignoredBegan = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 30.0), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.164
    )
    let ignoredChanged = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 30.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 0.172
    )
    #expect(!ignoredBegan && !ignoredChanged)
    _ = try await pipeline.renderFrame(at: 0.30)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0.0) - midAirY) < 1e-6)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Stale OS momentum 0.5s deadman expires and fades scrollbar; top-edge momentum bounces")
  func staleOSMomentumDeadmanAndTopEdgeBounce() async throws {
    // 1. Dropped .momentum(.ended) expires after 0.5 s and fades overlay scrollbar cleanly.
    let (_, pipeline) = await Self.makeScrollSession(
      contentHeight: 2_000.0, viewportHeight: 400.0, showsIndicators: true
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 30.0), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.10
    )
    _ = try await pipeline.renderFrame(at: 0.20)
    #expect(await pipeline.scrollBarOverlayState(for: 1)?.phase == .visible)
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.isActive == true)

    // 0.55 s later with no .momentum(.ended): deadman clears momentum & enters .holding.
    _ = try await pipeline.renderFrame(at: 0.65)
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.isActive == false)
    #expect(await pipeline.scrollBarOverlayState(for: 1)?.phase == .holding)
    _ = try await pipeline.renderFrame(at: 1.75)
    #expect(await pipeline.scrollBarOverlayState(for: 1) == nil)
    #expect(!(await pipeline.hasActiveAnimations))

    // 2. Top-edge native momentum crossing 0 launches negative bounce & suppresses stray ticks.
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 30), animated: false)
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -16.0), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 2.00
    )
    _ = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -28.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 2.008
    )
    let suppressed = await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -40.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 2.016
    )
    #expect(!suppressed)
    var minTopY = 0.0
    for frame in 1...180 {
      _ = try await pipeline.renderFrame(at: 2.008 + Double(frame) / 120.0)
      minTopY = min(minTopY, await pipeline.scrollOffset(for: 1)?.y ?? 0.0)
    }
    #expect(minTopY < -8.0 && minTopY > -400.0 * 0.28)
    #expect(abs(await pipeline.scrollOffset(for: 1)?.y ?? 99.0) < 0.05)
  }

  @Test(
    "Idle-wake offset and scroll restart the hold, hidden end syncs and cancel suppresses"
  )
  func idleWakeBarSyncHiddenMomentumEndAndSyntheticCancel() async throws {
    // A timestamped scroll after idle starts a fresh hold.
    let (_, barPipe) = await Self.makeScrollSession(
      contentHeight: 2_000.0, viewportHeight: 400.0, showsIndicators: true
    )
    await barPipe.setScrollOffset(for: 1, offset: SIMD2(0, 80), animated: false)
    _ = await barPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 12.0), phase: .discrete, isPrecise: false, timestamp: 5.00
    )
    _ = try await barPipe.renderFrame(at: 5.04)
    #expect(await barPipe.scrollBarOverlayState(for: 1)?.opacity == 1)
    _ = try await barPipe.renderFrame(at: 5.49)
    #expect(await barPipe.scrollBarOverlayState(for: 1)?.phase == .holding)
    _ = try await barPipe.renderFrame(at: 6.14)
    #expect(await barPipe.scrollBarOverlayState(for: 1) == nil)

    // 2. Blocker 4: Hidden-indicator container returns true on .momentum(.ended) for final sync.
    let (_, hiddenPipe) = await Self.makeScrollSession(
      contentHeight: 2_000.0, viewportHeight: 400.0, showsIndicators: false
    )
    _ = await hiddenPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20.0), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.10
    )
    let endedChanged = await hiddenPipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .momentum, momentumPhase: .ended,
      isPrecise: true, hasNativePhases: true, timestamp: 0.12
    )
    #expect(endedChanged)
    #expect(await hiddenPipe.virtualScrollSyncSnapshot(for: [1]).first?.isActive == false)

    // 3. Blocker 5: Synthetic .cancelled during native overscroll sets suppressOSMomentum.
    _ = await hiddenPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -80.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.20
    )
    let cancelled = await hiddenPipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .cancelled, isPrecise: true,
      hasNativePhases: false, timestamp: 0.22
    )
    #expect(cancelled)
    #expect(await hiddenPipe.hasActiveAnimations)
    let stray = await hiddenPipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, -30.0), phase: .momentum, momentumPhase: .changed,
      isPrecise: true, hasNativePhases: true, timestamp: 0.23
    )
    #expect(!stray)

    // 4. 2D container reserves bottom-right corner clearance when both scrollbars are visible.
    let rect2D = LayoutRect(x: 0, y: 0, width: 240, height: 200)
    let v2D = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: rect2D, contentSize: SIMD2(1_000.0, 1_000.0), offset: SIMD2(760.0, 800.0),
        axis: .vertical, axisLock: .none
      )
    )
    let h2D = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: rect2D, contentSize: SIMD2(1_000.0, 1_000.0), offset: SIMD2(760.0, 800.0),
        axis: .horizontal, axisLock: .none
      )
    )
    #expect(v2D.y + v2D.height < h2D.y - 2.0)
    #expect(h2D.x + h2D.width < v2D.x - 2.0)
  }
}
