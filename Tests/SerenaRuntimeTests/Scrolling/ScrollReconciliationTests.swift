import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Scroll reconciliation, phases and indicators")
struct ScrollReconciliationTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func scroller(base: Double = 0, content: Double = 4_000) -> NodeDescriptor {
    var node = NodeDescriptor(
      id: 1, style: CompactStyle(width: .points(240), height: .points(200)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true, scrollAxisLock: .vertical, scrollShowsIndicators: false,
      scrollContentSizeOverride: SIMD2(240, content), virtualScrollBaseOffset: base
    )
    node.observesScrollPhase = true
    return node
  }

  @RenderActor
  private static func reconcile(_ node: NodeDescriptor, in pipeline: RenderPipeline) {
    let spec = ScrollSpec(
      node: node, contentSize: node.scrollContentSizeOverride ?? .zero,
      viewportSize: SIMD2(240, 200)
    )
    pipeline.scroll.reconcile(for: node.id, spec: spec)
  }

  @Test("A prepend translates the live drag and its raw finger origin exactly once")
  @RenderActor
  func drag() throws {
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    var node = Self.scroller(base: 300)
    Self.reconcile(node, in: pipeline)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .mayBegin, isPrecise: true, timestamp: 0.10)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 20), phase: .changed, isPrecise: true, timestamp: 0.11)
    node.virtualScrollBaseOffset = 1_300
    node.virtualScrollOffsetDelta = 1_000
    node.scrollAdjustmentGeneration = 1
    Self.reconcile(node, in: pipeline)
    Self.reconcile(node, in: pipeline)
    #expect(pipeline.scrollOffset(for: 1)?.y == 1_320)
    #expect(pipeline.childScrollOffsets()[1]?.y == 20)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 18), phase: .changed, isPrecise: true, timestamp: 0.12)
    #expect(pipeline.scrollOffset(for: 1)?.y == 1_338)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true, timestamp: 0.13)
    #expect(pipeline.hasPendingScrollUpdates)
    let changes = try #require(pipeline.takeScrollUpdates()).phases
    #expect(changes.map(\.from) == [.idle, .tracking, .interacting])
    #expect(changes.map(\.to) == [.tracking, .interacting, .decelerating])
    #expect(!pipeline.hasPendingScrollUpdates)
    for i in 0..<300 {
      _ = pipeline.scroll.step(dt: 0.02, now: 0.15 + 0.02 * Double(i))
      if !pipeline.hasActiveAnimations { break }
    }
    #expect(pipeline.takeScrollUpdates()?.phases.map(\.to) == [.idle])
  }

  @Test("Fling survives zero-base content growth and coalesced adjustments, until explicit jump")
  @RenderActor
  func fling() throws {
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    Self.reconcile(Self.scroller(), in: pipeline)
    pipeline.fling(nodeID: 1, velocity: SIMD2(0, 2_400))
    _ = pipeline.scroll.step(dt: 0.01, now: 0.01)
    let before = try #require(pipeline.scrollSnapKinematics(for: 1))
    var node = Self.scroller(content: 8_000)
    Self.reconcile(node, in: pipeline)
    #expect(pipeline.scrollSnapKinematics(for: 1)?.velocity == before.velocity)
    #expect(pipeline.scrollOffset(for: 1) == before.offset)
    node.scrollAdjustmentGeneration = 4
    node.virtualScrollOffsetDelta = 2_500
    node.virtualScrollBaseOffset = 2_500
    Self.reconcile(node, in: pipeline)
    let added = try #require(pipeline.scrollSnapKinematics(for: 1))
    #expect(added.offset.y == before.offset.y + 2_500)
    #expect(added.velocity == before.velocity)
    node.scrollAdjustmentGeneration = 6
    node.virtualScrollOffsetDelta = 2_400
    node.virtualScrollBaseOffset = 2_400
    Self.reconcile(node, in: pipeline)
    #expect(pipeline.scrollOffset(for: 1)?.y == added.offset.y - 100)
    #expect(pipeline.scrollSnapKinematics(for: 1)?.velocity == before.velocity)
    node.scrollJumpGeneration = 1
    node.virtualScrollBaseOffset = 0
    Self.reconcile(node, in: pipeline)
    #expect(pipeline.scrollOffset(for: 1) == .zero)
    #expect(!pipeline.hasActiveAnimations)
    #expect(pipeline.takeScrollUpdates()?.phases.map(\.to) == [.decelerating, .idle])
  }

  @Test("Relative edits shift both the current position and spring destination")
  @RenderActor
  func spring() throws {
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    var node = Self.scroller(base: 160)
    Self.reconcile(node, in: pipeline)
    pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 420), animated: true)
    _ = pipeline.scroll.step(dt: 0.01, now: 0.01)
    let before = try #require(pipeline.scrollSnapKinematics(for: 1))
    node.virtualScrollOffsetDelta = -40
    node.scrollAdjustmentGeneration = 1
    node.virtualScrollBaseOffset = 120
    Self.reconcile(node, in: pipeline)
    let after = try #require(pipeline.scrollSnapKinematics(for: 1))
    #expect(after.projectedOffset.y == 380)
    #expect(after.offset.y == before.offset.y - 40)
    #expect(after.velocity == before.velocity)
    for i in 1..<200 {
      _ = pipeline.scroll.step(dt: 0.01, now: Double(i + 1) * 0.01)
      if !pipeline.hasActiveAnimations { break }
    }
    #expect(pipeline.scrollOffset(for: 1)?.y == 380)
    #expect(pipeline.takeScrollUpdates()?.phases.map(\.to) == [.animating, .idle])
  }

  @Test("Disabled input releases an active gesture and unmounted observers discard queued events")
  @RenderActor
  func observation() {
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    var node = Self.scroller()
    Self.reconcile(node, in: pipeline)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 16), phase: .changed, isPrecise: true, timestamp: 1)
    node.scrollDisabled = true
    Self.reconcile(node, in: pipeline)
    let accepted = pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 16), phase: .changed, isPrecise: true, timestamp: 2)
    #expect(!accepted)
    #expect(pipeline.scrollOffset(for: 1)?.y == 16)
    #expect(!pipeline.hasActiveAnimations)
    #expect(pipeline.takeScrollUpdates()?.phases.map(\.to) == [.interacting, .idle])
    pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 300), animated: true)
    #expect(pipeline.hasPendingScrollUpdates)
    pipeline.scroll.remove(for: 1)
    node.observesScrollGeometry = true
    Self.reconcile(node, in: pipeline)
    #expect(pipeline.takeScrollUpdates()?.phases.isEmpty == true)
    pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 70))
    #expect(pipeline.hasPendingScrollUpdates)
    #expect(pipeline.takeScrollUpdates()?.phases.isEmpty == true)
    #expect(pipeline.childScrollOffsets()[1]?.y == 70)
    _ = pipeline.scroll.step(dt: 0.01, now: 3)
    #expect(!pipeline.hasPendingScrollUpdates)
  }

  @Test("Invalid geometry and offsets never introduce non-finite rendering coordinates")
  @RenderActor
  func nonFinite() throws {
    var node = Self.scroller(base: .infinity)
    node.virtualScrollOffsetDelta = .nan
    node.scrollContentInsets = EdgeInsets(top: .infinity, leading: -.infinity, bottom: -2)
    node.scrollIndicatorStyle = ScrollIndicatorStyle(
      thumbWidth: .nan, opacity: .nan, hoverOpacity: .infinity, cornerRadius: .nan,
      indicatorInsets: EdgeInsets(top: .nan)
    )
    node.scrollSizeAnchor = SIMD2(.infinity, 1)
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    Self.reconcile(node, in: pipeline)
    #expect(node.scrollIndicatorStyle == ScrollIndicatorStyle())
    #expect(node.scrollSizeAnchor == nil)
    #expect(node.scrollContentInsets == .zero)
    #expect(node.virtualScrollOffsetDelta == 0)
    #expect(pipeline.scrollOffset(for: 1) == .zero)
    #expect(pipeline.childScrollOffsets()[1] == .zero)
    let collapsed = ScrollIndicatorStyle(indicatorInsets: .all(1_000))
    let thumb = RenderPipeline.computeScrollBarThumb(
      containerRect: LayoutRect(x: 0, y: 0, width: 240, height: 200),
      contentSize: SIMD2(240, 800), offset: .zero, axis: .vertical, style: collapsed
    )
    #expect(thumb == nil)
  }

  @Test("Ordinary scroll aligns short content and follows size changes while pinned")
  @AppActor
  func anchors() async {
    let session = await AppSession.start(width: 240, height: 200)
    let pipeline = session.pipeline
    var node = Self.scroller()
    node.scrollContentSizeOverride = nil
    node.scrollInitialAnchor = SIMD2(0, 1)
    node.scrollSizeAnchor = SIMD2(0, 1)
    node.scrollAlignmentAnchor = SIMD2(0, 1)
    node.scrollContentInsets = EdgeInsets(top: 10, leading: 8, bottom: 20)
    node.children = [
      NodeDescriptor(id: 2, style: CompactStyle(height: .points(400), flexShrink: 0))
    ]
    let viewport = SIMD2<Float>(240, 200)
    await session.commit(root: node, viewport: viewport, at: 0)
    #expect(await pipeline.scrollOffset(for: 1)?.y == 230)
    #expect(await pipeline.childScrollOffsets()[1] == SIMD2(-8, 220))
    node.children[0].style.height = .points(440)
    await session.commit(root: node, viewport: viewport, at: 1)
    #expect(await pipeline.scrollOffset(for: 1)?.y == 270)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 50))
    node.children[0].style.height = .points(480)
    await session.commit(root: node, viewport: viewport, at: 2)
    #expect(await pipeline.scrollOffset(for: 1)?.y == 50)
    node.children[0].style.height = .points(100)
    await session.commit(root: node, viewport: viewport, at: 3)
    #expect(await pipeline.scrollOffset(for: 1)?.y == 0)
    #expect(await pipeline.childScrollOffsets()[1] == SIMD2(-8, -80))
  }

  @Test("Reserved chrome and indicator margins shorten the track without changing scroll progress")
  @AppActor
  func indicator() async throws {
    let session = await AppSession.start(width: 240, height: 200)
    let pipeline = session.pipeline
    var node = Self.scroller(content: 770)
    node.scrollContentInsets = EdgeInsets(top: 10, bottom: 20)
    node.scrollShowsIndicators = true
    let style = ScrollIndicatorStyle(
      thumbWidth: 8, opacity: 0.15, hoverOpacity: 0.80, cornerRadius: 2,
      trackless: false, indicatorInsets: EdgeInsets(bottom: 8, trailing: 9)
    )
    node.scrollIndicatorStyle = style.resolving(isDark: true)
    await session.commit(root: node, viewport: SIMD2(240, 200), at: 0)
    #expect(await pipeline.scrollGeometry(for: 1)?.contentSize.y == 800)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 600))
    _ = try await pipeline.renderFrame(at: 0.01)
    _ = try await pipeline.renderFrame(at: 0.10)
    let normal = await pipeline.framebuffer()
    let point = SIMD2<Float>(224, 150)
    let hits = await pipeline.pick(at: point).hits
    let response = await pipeline.updateIndicatorHover(hits: hits, at: point, timestamp: 0.11)
    #expect(response.target == 1)
    _ = try await pipeline.renderFrame(at: 0.41)
    let hover = await pipeline.framebuffer()
    #expect(hover.pixel(x: 224, y: 150).r > normal.pixel(x: 224, y: 150).r)
    #expect(hover.pixel(x: 224, y: 26).r > 0)
    #expect(hover.pixel(x: 224, y: 180).r == 0)
    #expect(hover.pixel(x: 234, y: 150).r == 0)
    let thumb = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: LayoutRect(x: 0, y: 0, width: 240, height: 200),
        contentSize: SIMD2(240, 800), offset: SIMD2(0, 600), axis: .vertical, style: style
      )
    )
    #expect(thumb.x == 220 && thumb.width == 8)
    #expect(thumb.y + thumb.height == 189)
  }

  @Test("A scrollbar measures the unobscured content and stays between both overlays")
  @AppActor
  func insetThumb() async throws {
    let session = await AppSession.start(width: 240, height: 200)
    let pipeline = session.pipeline
    var node = Self.scroller(content: 300)
    node.scrollShowsIndicators = true
    node.scrollIndicatorStyle = ScrollIndicatorStyle().resolving(isDark: true)
    node.scrollContentInsets = EdgeInsets(top: 40, bottom: 60)
    await session.commit(root: node, viewport: SIMD2(240, 200), at: 0)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 200))
    _ = try await pipeline.renderFrame(at: 0.01)
    _ = try await pipeline.renderFrame(at: 0.10)
    let frame = await pipeline.framebuffer()
    // The 94pt track ends at 137. A 100pt viewport shows one third of the 300pt document.
    #expect(frame.pixel(x: 234, y: 99).r == 0)
    #expect(frame.pixel(x: 234, y: 108).r > 0)
    #expect(frame.pixel(x: 234, y: 132).r > 0)
    #expect(frame.pixel(x: 234, y: 137).r == 0)
  }

  @Test("A short document's thumb compresses no faster than the rubber band stretches")
  func compression() throws {
    func thumb(_ offset: Double) throws -> LayoutRect {
      try #require(
        RenderPipeline.computeScrollBarThumb(
          containerRect: LayoutRect(x: 0, y: 0, width: 240, height: 600),
          contentSize: SIMD2(240, 670), offset: SIMD2(0, offset), axis: .vertical
        )
      )
    }
    let base = try thumb(0)
    let top = try thumb(-20)
    let bottom = try thumb(90)
    #expect(top.y == base.y)
    #expect(top.height < base.height && base.height - top.height <= 20)
    #expect(top.height == bottom.height)
    #expect(abs(bottom.y + bottom.height - 597) < 0.001)
    let extreme = try thumb(.greatestFiniteMagnitude)
    #expect(extreme.height == 26 && extreme.y == 571)
  }

  @Test("An active native contact uses neither idle GPU drains nor continuous frames")
  @RenderActor
  func nativeContact() throws {
    let pipeline = RenderPipeline(preferNativeWebGPU: false)
    var node = Self.scroller()
    node.scrollShowsIndicators = true
    Self.reconcile(node, in: pipeline)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .began, isPrecise: true,
      hasNativePhases: true, timestamp: 0
    )
    #expect(pipeline.scrollBarOverlayState(for: 1) == nil)
    pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 10), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.01
    )
    _ = pipeline.scroll.step(dt: 0.1, now: 0.11)
    #expect(pipeline.scrollBarOverlayState(for: 1)?.phase == .visible)
    #expect(!pipeline.hasActiveAnimations)
    #expect(!pipeline.trimGPUResources(hidden: false))
    #expect(pipeline.trimGPUResources(hidden: true))
    pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended, isPrecise: true,
      hasNativePhases: true, timestamp: 0.12
    )
    #expect(pipeline.trimGPUResources(hidden: false))
  }

  @Test("A compact scroll track still has room to show progress")
  func compactThumb() throws {
    let rect = LayoutRect(x: 0, y: 0, width: 240, height: 32)
    let thumb = try #require(
      RenderPipeline.computeScrollBarThumb(
        containerRect: rect, contentSize: SIMD2(240, 320), offset: SIMD2(0, 288), axis: .vertical
      )
    )
    #expect(thumb.height == 13 && thumb.y == 16)
  }
}
