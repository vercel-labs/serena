import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@testable import SerenaRuntime

@Suite("Overlay scroll indicator input")
struct ScrollIndicatorInputTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func scroller(bothAxes: Bool = false) -> NodeDescriptor {
    var node = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(360), height: .points(320)),
      visual: NodeVisual(background: .white, clipToBounds: true),
      scrollEnabled: true, scrollAxisLock: bothAxes ? .none : .vertical,
      scrollShowsIndicators: true,
      scrollContentSizeOverride: SIMD2(bothAxes ? 1_440 : 360, 1_280)
    )
    node.observesScrollPhase = true
    node.observesScrollGeometry = true
    return node
  }

  @RenderActor
  private static func pipeline(_ node: NodeDescriptor) async throws -> RenderPipeline {
    let session = await AppSession.start(width: 360, height: 320, preferNativeWebGPU: false)
    await session.commit(root: node, viewport: SIMD2(360, 320), at: 0)
    let pipeline = await session.pipeline
    _ = try pipeline.renderFrame(at: 0)
    return pipeline
  }

  @RenderActor
  private static func reveal(_ pipeline: RenderPipeline) throws {
    pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 320))
    _ = try pipeline.renderFrame(at: 0.01)
    _ = try pipeline.renderFrame(at: 0.11)
  }

  @Test("Only a visible bar claims the edge, holds at rest and fades on exit")
  @RenderActor
  func hover() async throws {
    let pipe = try await Self.pipeline(Self.scroller())
    let point = SIMD2<Float>(354, 92)
    let hits = pipe.pick(at: point).hits
    #expect(pipe.updateIndicatorHover(hits: hits, at: point, timestamp: 0).target == nil)
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0, jump: false) == nil)
    try Self.reveal(pipe)
    let outside = SIMD2<Float>(343, 92)
    #expect(pipe.updateIndicatorHover(hits: hits, at: outside, timestamp: 0.12).target == nil)
    let edge = SIMD2<Float>(344, 92)
    let entered = pipe.updateIndicatorHover(hits: hits, at: edge, timestamp: 0.13)
    #expect(pipe.beginIndicatorPress(hits: hits, at: edge, timestamp: 0.13, jump: false) == nil)
    #expect(entered.target == 1 && entered.changed)
    #expect(pipe.frameDemand == .animation)
    _ = try pipe.renderFrame(at: 0.15)
    #expect(pipe.scroll.containers[1]?.indicatorTrackVisible(for: .vertical) == false)
    #expect(pipe.frameDemand == .deadline(0.18))
    _ = try pipe.renderFrame(at: 0.19)
    #expect(pipe.scroll.containers[1]?.indicatorTrackVisible(for: .vertical) == true)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 0)
    _ = try pipe.renderFrame(at: 0.25)
    let partial = try #require(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical))
    #expect(partial > 0 && partial < 1)
    _ = try pipe.renderFrame(at: 2)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 1)
    #expect(pipe.scrollBarOverlayState(for: 1)?.phase == .visible)
    #expect(pipe.frameDemand == .idle)
    #expect(!pipe.updateIndicatorHover(hits: hits, at: point, timestamp: 2.01).changed)
    #expect(pipe.updateIndicatorHover(hits: [], at: nil, timestamp: 2.02).changed)
    _ = try pipe.renderFrame(at: 2.51)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 1)
    _ = try pipe.renderFrame(at: 2.64)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 1)
    #expect(pipe.scrollBarOverlayState(for: 1)?.phase == .fadingOut)
    #expect(pipe.updateIndicatorHover(hits: hits, at: point, timestamp: 2.64).target == nil)
    _ = try pipe.renderFrame(at: 4)
    #expect(pipe.scrollBarOverlayState(for: 1) == nil)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 0)
    #expect(pipe.frameDemand == .idle)
  }

  @Test("Thumb keeps the grab point across lateral movement and clamps without flinging")
  @RenderActor
  func drag() async throws {
    let pipe = try await Self.pipeline(Self.scroller())
    try Self.reveal(pipe)
    let point = SIMD2<Float>(355, 112)
    let hits = pipe.pick(at: point).hits
    pipe.fling(nodeID: 1, velocity: SIMD2(0, 2_400))
    _ = pipe.takeScrollUpdates()
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.15, jump: false) == 1)
    #expect(pipe.scrollOffset(for: 1)?.y == 320)
    #expect(pipe.scrollSnapKinematics(for: 1)?.velocity == .zero)
    #expect(pipe.takeScrollUpdates()?.phases.map(\.to) == [.interacting])
    #expect(pipe.continueIndicatorPress(for: 1, at: SIMD2(295, 180), timestamp: 0.2))
    let moved = try #require(pipe.scrollOffset(for: 1))
    #expect(abs(moved.y - 597) < 0.5)
    #expect(pipe.scroll.containers[1]?.indicator.state.mode.captured == true)
    #expect(
      !pipe.handleScrollGesture(
        nodeID: 1, delta: SIMD2(0, 60), phase: .momentum, momentumPhase: .changed,
        isPrecise: true, hasNativePhases: true, timestamp: 0.21
      ))
    #expect(pipe.scrollOffset(for: 1) == moved)
    #expect(pipe.continueIndicatorPress(for: 1, at: SIMD2(-150, 500), timestamp: 0.22))
    #expect(pipe.scrollOffset(for: 1) == SIMD2(0, 960))
    #expect(pipe.continueIndicatorPress(for: 1, at: SIMD2(900, -90), timestamp: 0.23))
    #expect(pipe.scrollOffset(for: 1) == .zero)
    // Hold beyond the native momentum timeout while the renderer keeps ticking.
    _ = try pipe.renderFrame(at: 0.80)
    #expect(pipe.endIndicatorPress(for: 1, at: point, timestamp: 0.81))
    #expect(pipe.takeScrollUpdates()?.phases.map(\.to) == [.idle])
    #expect(
      !pipe.handleScrollGesture(
        nodeID: 1, delta: SIMD2(0, 60), phase: .momentum, momentumPhase: .changed,
        isPrecise: true, hasNativePhases: true, timestamp: 0.82
      ))
    _ = try pipe.renderFrame(at: 2)
    #expect(abs((pipe.scrollOffset(for: 1)?.y ?? 0) - 320) < 0.001)
    #expect(pipe.scrollBarOverlayState(for: 1)?.phase == .visible)
    #expect(pipe.frameDemand == .idle)
  }

  @Test("Horizontal paging and Option-click dragging leave the vertical position unchanged")
  @RenderActor
  func horizontalTrack() async throws {
    let pipe = try await Self.pipeline(Self.scroller(bothAxes: true))
    try Self.reveal(pipe)
    let point = SIMD2<Float>(289, 314)
    let hits = pipe.pick(at: point).hits
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.2, jump: false) == 1)
    #expect(pipe.scrollSnapKinematics(for: 1)?.projectedOffset == SIMD2(350, 320))
    _ = try pipe.renderFrame(at: 0.21)
    let moving = try #require(pipe.scrollOffset(for: 1))
    #expect(moving.x > 0 && moving.x < 350 && moving.y == 320)
    #expect(pipe.endIndicatorPress(for: 1, at: point, timestamp: 0.22))
    _ = try pipe.renderFrame(at: 0.6)
    #expect(pipe.scrollOffset(for: 1) == SIMD2(350, 320))
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .horizontal) == 1)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 0)
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.61, jump: true) == 1)
    let hit = try #require(hits.first { $0.nodeID == 1 })
    let bar = try #require(pipe.indicatorGeometry(hit, axis: .horizontal))
    #expect(abs(bar.thumb.x + bar.thumb.width / 2 - point.x) < 0.01)
    #expect(pipe.continueIndicatorPress(for: 1, at: SIMD2(500, 30), timestamp: 0.62))
    #expect(pipe.scrollOffset(for: 1) == SIMD2(1_080, 320))
    #expect(pipe.endIndicatorPress(for: 1, at: nil, timestamp: 0.63))
    #expect(pipe.scrollOffset(for: 1) == SIMD2(1_080, 320))
    #expect(pipe.scroll.trackedIndicator == nil)
  }

  @Test("Holding the track repeats after half a second and stops when the thumb arrives")
  @RenderActor
  func heldTrack() async throws {
    var node = Self.scroller()
    node.scrollContentSizeOverride = SIMD2(360, 4_000)
    let pipe = try await Self.pipeline(node)
    try Self.reveal(pipe)
    let point = SIMD2<Float>(354, 270)
    let hits = pipe.pick(at: point).hits
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.2, jump: false) == 1)
    #expect(pipe.scrollSnapKinematics(for: 1)?.projectedOffset.y == 630)
    _ = try pipe.renderFrame(at: 0.69)
    #expect(pipe.scrollOffset(for: 1)?.y == 630)
    #expect(pipe.frameDemand == .deadline(0.7))
    for index in 0..<10 {
      _ = try pipe.renderFrame(at: 0.701 + Double(index) * 0.051)
      let target = try #require(pipe.scrollSnapKinematics(for: 1)?.projectedOffset.y)
      #expect(target == min(940 + 310 * Double(index), 3_110))
    }
    _ = try pipe.renderFrame(at: 2)
    #expect(pipe.scrollOffset(for: 1)?.y == 3_110)
    #expect(pipe.frameDemand == .idle)
    #expect(pipe.endIndicatorPress(for: 1, at: point, timestamp: 2.01))
    let reverse = SIMD2<Float>(354, 25)
    #expect(pipe.beginIndicatorPress(hits: hits, at: reverse, timestamp: 2.02, jump: false) == 1)
    #expect(pipe.endIndicatorPress(for: 1, at: nil, timestamp: 2.03))
    _ = try pipe.renderFrame(at: 3)
    #expect(pipe.scrollOffset(for: 1)?.y == 2_800)
    #expect(pipe.scroll.containers[1]?.indicator.state.pageTimer == nil)
  }

  @Test("A viewport resize stops track repeat without releasing the captured press")
  @RenderActor
  func resizeHeldTrack() async throws {
    var node = Self.scroller()
    node.scrollContentSizeOverride = SIMD2(360, 4_000)
    let pipe = try await Self.pipeline(node)
    try Self.reveal(pipe)
    let point = SIMD2<Float>(354, 270)
    let hits = pipe.pick(at: point).hits
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.2, jump: false) == 1)
    _ = try pipe.renderFrame(at: 0.69)
    node.virtualScrollBaseOffset = 630
    var spec = ScrollSpec(
      node: node, contentSize: SIMD2(360, 4_000), viewportSize: SIMD2(360, 320))
    pipe.scroll.reconcile(for: 1, spec: spec)
    #expect(pipe.frameDemand == .deadline(0.7))
    spec.viewportSize.x = 290
    pipe.scroll.reconcile(for: 1, spec: spec)
    #expect(pipe.frameDemand == .idle)
    _ = try pipe.renderFrame(at: 0.8)
    #expect(pipe.scrollSnapKinematics(for: 1)?.projectedOffset.y == 630)
    #expect(pipe.endIndicatorPress(for: 1, at: nil, timestamp: 0.81))
  }

  @Test("A remount retains capture, while disabling or removing a scroller releases it")
  @RenderActor
  func remount() async throws {
    var node = Self.scroller()
    let pipe = try await Self.pipeline(node)
    try Self.reveal(pipe)
    let point = SIMD2<Float>(354, 92)
    let hits = pipe.pick(at: point).hits
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.15, jump: false) == 1)
    node.virtualScrollBaseOffset = 320
    func spec(_ node: NodeDescriptor) -> ScrollSpec {
      ScrollSpec(node: node, contentSize: SIMD2(360, 1_280), viewportSize: SIMD2(360, 320))
    }
    pipe.scroll.reconcile(for: 1, spec: spec(node))
    #expect(pipe.continueIndicatorPress(for: 1, at: SIMD2(354, 160), timestamp: 0.2))
    let before = pipe.scrollOffset(for: 1)
    node.scrollDisabled = true
    pipe.scroll.reconcile(for: 1, spec: spec(node))
    #expect(!pipe.continueIndicatorPress(for: 1, at: SIMD2(354, 300), timestamp: 0.21))
    #expect(pipe.scrollOffset(for: 1) == before)
    #expect(pipe.updateIndicatorHover(hits: hits, at: point, timestamp: 0.22).target == nil)
    #expect(pipe.scroll.trackedIndicator == nil)
    node.scrollDisabled = false
    pipe.scroll.reconcile(for: 1, spec: spec(node))
    #expect(pipe.beginIndicatorPress(hits: hits, at: point, timestamp: 0.23, jump: false) == 1)
    pipe.scroll.remove(for: 1)
    pipe.scroll.reconcile(for: 1, spec: spec(node))
    #expect(!pipe.endIndicatorPress(for: 1, at: point, timestamp: 0.24))
    #expect(pipe.scrollOffset(for: 1)?.y == 320)
  }

  @Test("A transformed scroller respects occluding siblings and maps movement in local points")
  @RenderActor
  func transformAndOcclusion() async throws {
    var node = Self.scroller()
    node.visual = NodeVisual(
      background: .white, clipToBounds: true,
      transform: .init(scale: SIMD2(repeating: 0.5), scaleAnchor: .zero)
    )
    let cover = NodeDescriptor(
      id: 2,
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: 20, left: 160),
        width: .points(20), height: .points(20)
      ),
      visual: NodeVisual(background: .black)
    )
    let root = NodeDescriptor(
      id: 3, style: CompactStyle(width: .points(360), height: .points(320)),
      children: [node, cover]
    )
    let pipe = try await Self.pipeline(root)
    try Self.reveal(pipe)
    let blocked = SIMD2<Float>(177, 30)
    let hits = pipe.pick(at: blocked).hits
    #expect(hits.first?.nodeID == 2 && hits.contains(where: { $0.nodeID == 1 }))
    #expect(pipe.updateIndicatorHover(hits: hits, at: blocked, timestamp: 0.13).target == nil)
    #expect(pipe.beginIndicatorPress(hits: hits, at: blocked, timestamp: 0.14, jump: false) == nil)
    let start = SIMD2<Float>(177, 46)
    let picked = pipe.pick(at: start).hits
    #expect(pipe.beginIndicatorPress(hits: picked, at: start, timestamp: 0.16, jump: false) == 1)
    #expect(pipe.endIndicatorPress(for: 1, at: SIMD2(100, 80), timestamp: 0.20))
    #expect(abs((pipe.scrollOffset(for: 1)?.y ?? 0) - 597) < 0.5)
  }

  @Test("Scrolling under a stationary pointer expands immediately on the first sample")
  @RenderActor
  func scrollUnderPointer() async throws {
    let pipe = try await Self.pipeline(Self.scroller())
    let point = SIMD2<Float>(354, 92)
    let hits = pipe.pick(at: point).hits
    pipe.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 320), phase: .changed, isPrecise: true, hasNativePhases: true,
      timestamp: 0.1)
    let hover = pipe.updateIndicatorHover(hits: hits, at: point, timestamp: 0.1, scrolling: true)
    #expect(hover.target == 1 && hover.changed)
    #expect(pipe.scroll.containers[1]?.indicatorExpansion(for: .vertical) == 1)
    pipe.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, hasNativePhases: true,
      timestamp: 0.11)
    _ = try pipe.renderFrame(at: 2)
    #expect(pipe.scrollBarOverlayState(for: 1)?.opacity == 1)
    #expect(pipe.frameDemand == .idle)
  }

  @Test("Interrupted hover rejects stale deadlines and supports immediate expansion")
  func timing() throws {
    var machine = StateMachineRunner<ScrollIndicatorMachine>(initialState: .init())
    machine.send(.enter(.hover(.vertical), now: 0, immediate: false))
    let attempt = try #require(machine.state.appearance.attempt)
    machine.send(.enter(.idle, now: 0.02, immediate: false))
    machine.send(.enter(.hover(.horizontal), now: 0.03, immediate: false))
    let waiting = machine.state.appearance
    machine.send(.tick(attempt, now: 1))
    #expect(machine.state.appearance == waiting)
    machine.send(.enter(.hover(.horizontal), now: 1.1, immediate: true))
    #expect(machine.state.appearance == .expanded(.horizontal))
  }
}
