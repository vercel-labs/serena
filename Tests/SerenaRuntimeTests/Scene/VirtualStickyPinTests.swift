import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import Testing

@Suite("Virtual sticky headers")
struct VirtualStickyPinTests {
  init() { ensureTestGPUBackendRegistered() }

  private static let start = 37_000_001.25
  private static let viewport = SIMD2<Float>(120, 88)

  private static func slice(base: Double, rowTop: Float = 0) -> NodeDescriptor {
    let badge = NodeDescriptor(
      id: 3,
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: 4, left: 12),
        width: .points(14), height: .points(14)
      ),
      visual: NodeVisual(background: Color(red: 0, green: 0, blue: 1, alpha: 1))
    )
    let header = NodeDescriptor(
      id: 2,
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: 2, right: 0, left: 0),
        height: .points(24)
      ),
      visual: NodeVisual(
        background: Color(red: 1, green: 0, blue: 0, alpha: 1),
        layer: .init(
          zIndex: 10,
          stickyPin: StickyPinSpec(
            scrollContainerID: 1, pinTop: 2, minContentY: 2, maxContentY: start + 44.5
          )
        )
      ),
      children: [badge]
    )
    let row = NodeDescriptor(
      id: 4,
      style: CompactStyle(
        position: .absolute, insets: PositionInsets(top: rowTop, right: 0, left: 0),
        height: .points(120)
      ),
      visual: NodeVisual(background: Color(red: 0, green: 1, blue: 0, alpha: 1))
    )
    var list = NodeDescriptor(
      id: 1,
      style: CompactStyle(border: .all(2), width: .points(120), height: .points(88)),
      visual: NodeVisual(
        background: .black, borderColor: .white, borderWidth: 2, cornerRadii: SIMD4(repeating: 8)
      ),
      scrollEnabled: true, scrollAxisLock: .vertical, scrollShowsIndicators: false,
      scrollContentSizeOverride: SIMD2(120, 42_000_000), virtualScrollBaseOffset: base,
      children: [header, row]
    )
    list.scrollContentInsets = .all(2)
    return list
  }

  @Test("Pin and badge retain their location across a multi-million point scroll before remount")
  @RenderActor
  func largeJump() async throws {
    let session = await AppSession.start(width: 120, height: 88, clearColor: .black)
    let pipeline = await session.pipeline
    await session.commit(root: Self.slice(base: 0), viewport: Self.viewport, at: 0)
    _ = try pipeline.renderFrame(at: 0)
    pipeline.scroll(nodeID: 1, delta: SIMD2(0, Self.start))
    _ = try pipeline.renderFrame(at: 0.01)
    #expect(pipeline.scrollOffset(for: 1)?.y == Self.start)
    #expect(pipeline.pick(at: SIMD2(60, 12)).rect?.y == 2)
    let badge = pipeline.pick(at: SIMD2(18, 12))
    #expect(badge.nodeID == 3 && badge.rect?.y == 6)
    let frame = pipeline.framebuffer()
    MediaTestHelpers.expectDominantRed(frame.pixel(x: 60, y: 12))
    MediaTestHelpers.expectDominantBlue(frame.pixel(x: 18, y: 12))
    #expect(await session.commitCount == 1)
  }

  @Test("Fractional push-off, clipping and row hits agree across a virtual slice remount")
  @RenderActor
  func pushOff() async throws {
    let session = await AppSession.start(width: 120, height: 88, clearColor: .black)
    let pipeline = await session.pipeline
    await session.commit(root: Self.slice(base: Self.start), viewport: Self.viewport, at: 0)
    #expect(pipeline.pick(at: SIMD2(60, 12)).nodeID == 2)
    _ = try pipeline.renderFrame(at: 0)
    let rowY = try #require(pipeline.pick(at: SIMD2(60, 42)).rect?.y)
    pipeline.scroll(nodeID: 1, delta: SIMD2(0, 26.75))
    _ = try pipeline.renderFrame(at: 0.01)
    // The next section starts at 44.5 - 26.75 = 17.75pt. A 24pt header ends there.
    func checkHits() {
      let header = pipeline.pick(at: SIMD2(60, 8))
      #expect(header.nodeID == 2 && header.rect?.y == -6.25)
      let badge = pipeline.pick(at: SIMD2(18, 8))
      #expect(badge.nodeID == 3 && badge.rect?.y == -2.25)
      let row = pipeline.pick(at: SIMD2(60, 42))
      #expect(row.nodeID == 4 && row.rect?.y == rowY - 26.75)
      #expect(pipeline.pick(at: SIMD2(60, 1)).nodeID == 1)
    }
    checkHits()
    // The app committed a slice 2.75pt behind the live position.
    let slice = Self.slice(base: Self.start + 24, rowTop: -24)
    await session.commit(root: slice, viewport: Self.viewport, at: 0.02)
    checkHits()
    _ = try pipeline.renderFrame(at: 0.03)
    checkHits()
    let frame = pipeline.framebuffer()
    #expect(frame.pixel(x: 60, y: 1).g == 255)
    MediaTestHelpers.expectDominantRed(frame.pixel(x: 60, y: 8))
    MediaTestHelpers.expectDominantBlue(frame.pixel(x: 18, y: 8))
    MediaTestHelpers.expectDominantGreen(frame.pixel(x: 60, y: 20))
  }
}
