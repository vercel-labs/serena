import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Discrete caret blink")
struct CaretBlinkTests {
  @Test("Reset and removal fence stale ticks, unrelated frames do not postpone the next tick")
  func attempts() throws {
    var clock = StateMachineRunner<CaretBlinkMachine>(initialState: .solid)
    #expect(clock.send(.frame(hasCaret: true)).isEmpty)
    #expect(clock.send(.configure(enabled: true)).isEmpty)
    #expect(clock.send(.frame(hasCaret: false)).isEmpty)
    let first = Attempt(rawValue: 1)
    #expect(clock.send(.frame(hasCaret: true)) == .one(.start(first)))
    #expect(clock.send(.tick(first)) == .one(.present))
    #expect(!clock.state.isVisible)
    #expect(clock.send(.frame(hasCaret: true)).isEmpty)
    #expect(!clock.state.isVisible)
    #expect(clock.send(.configure(enabled: true)) == .one(.stop))
    #expect(clock.state.isVisible)
    let second = Attempt(rawValue: 2)
    #expect(clock.send(.frame(hasCaret: true)) == .one(.start(second)))
    #expect(clock.send(.tick(first)).isEmpty)
    #expect(clock.state.isVisible)
    #expect(clock.send(.tick(second)) == .one(.present))
    #expect(clock.send(.frame(hasCaret: false)) == .one(.stop))
    #expect(clock.state.isVisible)
    #expect(clock.send(.tick(second)).isEmpty)
    #expect(clock.send(.configure(enabled: false)).isEmpty)
    #expect(clock.send(.frame(hasCaret: true)).isEmpty)
  }

  @RenderActor
  private func scene(scale: Float = 1) -> RenderPipeline {
    let pipeline = RenderPipeline(
      width: 64, height: 64, preferNativeWebGPU: false
    )
    let rect = LayoutRect(x: 0, y: 0, width: 64, height: 64)
    var visual = NodeVisual(background: .black)
    visual.caretColor = .white
    visual.caretRects = [LayoutRect(x: 20.4, y: 24.1, width: 1.5, height: 19.7)]
    visual.selectionHighlightColor = .white
    visual.selectionHighlightRects = [
      LayoutRect(x: 3.1, y: 4.4, width: 20.3, height: 9.8),
      LayoutRect(x: 3.1, y: 14.2, width: 20.3, height: 9.6),
    ]
    visual.imeUnderlineRects = [LayoutRect(x: 5.2, y: 42.8, width: 15.2, height: 1)]
    let payload = PresentedNodePayload(
      nodeID: 1, parentID: nil, childIDs: [], key: nil, role: "text", label: nil,
      layoutRect: rect, contentInsetOrigin: .zero, visual: visual,
      textInstances: [], scrollSpec: nil, provenance: SourceProvenance()
    )
    pipeline.apply(
      SceneCommit(
        commitID: 1, timestamp: 0, viewport: SIMD2(64, 64), scale: scale,
        animateInsertions: false,
        targets: [
          SceneTargetNode(
            id: 1, rect: rect, fill: .black, transition: .identity, layoutCurve: .instant
          )
        ],
        nodes: [payload], atlasGlyphPages: []
      ))
    return pipeline
  }

  @Test("Insertion and composition strokes snap to device pixels with continuous selection")
  @RenderActor
  func pixelBoundaries() throws {
    for scale: Float in [1, 1.25, 2] {
      let pipeline = scene(scale: scale)
      defer { pipeline.closeWindowResources() }
      _ = try pipeline.renderFrame(at: 0)
      let encoder = pipeline.encoder
      let n = encoder.instanceBuffer.count
      try #require(n >= 4)
      let caret = encoder.instanceBuffer[n - 1].rect
      let underline = encoder.instanceBuffer[n - 2].rect
      let second = encoder.instanceBuffer[n - 3].rect
      let first = encoder.instanceBuffer[n - 4].rect
      #expect(first.y + first.w == second.y)
      #expect(caret.z == (1.5 * scale).rounded())
      #expect(underline.w == scale.rounded())
      for rect in [first, second, caret, underline] {
        #expect(rect == rect.rounded(.toNearestOrAwayFromZero))
      }
    }
  }

  @Test("Idle caret wakes at most twice a second and blinks independently of the IME underline")
  @RenderActor
  func timer() async throws {
    let pipeline = scene()
    let (events, continuation) = AsyncStream<ContinuousClock.Instant>.makeStream()
    // On standalone WASI, Swift 6.4.4's single-threaded CooperativeExecutor wakes shorter
    // Task.sleep timers behind an earlier longer deadline; omit the competing 10s guard so
    // the 500ms caret timer ticks on schedule.
    #if !os(WASI)
      let timeout = Task {
        try? await Task.sleep(for: .seconds(10))
        continuation.finish()
      }
    #endif
    defer {
      #if !os(WASI)
        timeout.cancel()
      #endif
      pipeline.closeWindowResources()
    }
    pipeline.resetCaretBlink { continuation.yield(.now) }
    let start = ContinuousClock.now
    let visible = try pipeline.renderFrame(at: 0)
    #expect(!pipeline.hasActiveAnimations && pipeline.encoder.hasCaret)
    var ticks = 0
    for await instant in events {
      ticks += 1
      #expect(start.duration(to: instant) >= .milliseconds(ticks * 500))
      let frame = try pipeline.renderFrame(at: Double(ticks) * 0.5)
      #expect(frame.instanceCount == visible.instanceCount - ticks % 2)
      #expect(!pipeline.hasActiveAnimations && pipeline.lastCommitID == 1)
      if ticks == 2 { break }
    }
    #expect(ticks == 2)
  }

  @Test("Headless and hidden frames have no caret timer")
  @RenderActor
  func frozen() throws {
    let headless = scene()
    let first = try headless.renderFrame(at: 0)
    let later = try headless.renderFrame(at: 5.5)
    #expect(first.instanceCount == later.instanceCount)
    #expect(headless.caretBlink.isVisible && !headless.caretBlink.isRunning)
    headless.resetCaretBlink {}
    _ = try headless.renderFrame(at: 6)
    #expect(headless.caretBlink.isRunning)
    headless.trimGPUResources(hidden: true)
    #expect(!headless.caretBlink.isRunning)
    _ = try headless.renderFrame(at: 7)
    #expect(headless.caretBlink.isRunning)
    headless.closeWindowResources()
    #expect(!headless.caretBlink.isRunning)
  }
}
