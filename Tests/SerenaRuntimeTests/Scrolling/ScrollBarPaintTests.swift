import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import Testing

@testable import SerenaRuntime

@Suite("Overlay scroller geometry and compositing")
struct ScrollBarPaintTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func scroller(dark: Bool) async throws -> RenderPipeline {
    let backdrop: Color = dark ? .srgb(red: 0.12, green: 0.12, blue: 0.12) : .white
    let session = await AppSession.start(width: 720, height: 640, clearColor: backdrop)
    let pipeline = session.pipeline
    var node = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(360), height: .points(320)),
      visual: NodeVisual(background: backdrop, clipToBounds: true),
      scrollEnabled: true, scrollAxisLock: .vertical, scrollShowsIndicators: true,
      scrollContentSizeOverride: SIMD2(360, 1_280)
    )
    node.scrollIndicatorStyle = ScrollIndicatorStyle().resolving(isDark: dark)
    await session.commit(root: node, viewport: SIMD2(360, 320), scale: 2, at: 0)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 320))
    _ = try await pipeline.renderFrame(at: 0.01)
    return pipeline
  }

  @Test("Thumb and track match native light and dark profiles at 2×", arguments: [false, true])
  @AppActor
  func appearance(dark: Bool) async throws {
    let pipeline = try await scroller(dark: dark)
    let thin = await pipeline.framebuffer()
    let background = dark ? 31 : 255
    let thumb = dark ? 154 : 128
    check(thin, x: 701, y: 224, gray: background)
    check(thin, x: 702, y: 224, gray: thumb)
    check(thin, x: 713, y: 224, gray: thumb)
    check(thin, x: 714, y: 224, gray: background)
    check(thin, x: 709, y: 500, gray: background)

    let point = SIMD2<Float>(355, 112)
    let hits = await pipeline.pick(at: point).hits
    let hovered = await pipeline.updateIndicatorHover(hits: hits, at: point, timestamp: 0.1)
    #expect(hovered.target == 1)
    _ = try await pipeline.renderFrame(at: 0.4)
    let hover = await pipeline.framebuffer()
    let track = dark ? 42 : 243
    let expanded = dark ? 159 : 122
    check(hover, x: 691, y: 224, gray: background)
    check(hover, x: 692, y: 224, gray: expanded)
    check(hover, x: 713, y: 224, gray: expanded)
    check(hover, x: 714, y: 224, gray: background)
    check(hover, x: 692, y: 500, gray: track)
    check(hover, x: 692, y: 163, gray: track)
    check(hover, x: 692, y: 6, gray: background)
    check(hover, x: 702, y: 5, gray: background)
    check(hover, x: 702, y: 634, gray: background)
  }

  @Test("Hover reveals the track before the thumb grows through the sampled native widths")
  @RenderActor
  func expansion() async throws {
    let pipeline = try await scroller(dark: false)
    let point = SIMD2<Float>(355, 112)
    let hits = pipeline.pick(at: point).hits
    let hover = pipeline.updateIndicatorHover(hits: hits, at: point, timestamp: 0.1)
    #expect(hover.target == 1)
    // Milliseconds after entry and width in points, sampled from a 2× NSScrollView.
    let samples = [
      (45, 6), (55, 6), (88, 6), (99, 7), (110, 8), (121, 9), (133, 9),
      (143, 10), (154, 10), (165, 10), (176, 10), (188, 11),
    ]
    for (ms, width) in samples {
      _ = try pipeline.renderFrame(at: 0.1 + Double(ms) / 1_000)
      let frame = pipeline.framebuffer()
      let thumb = (686..<720).count { frame.pixel(x: $0, y: 224).r < 200 }
      let track = (686..<720).count { frame.pixel(x: $0, y: 500).r < 250 }
      #expect(thumb == 2 * width, "Thumb at \(ms) ms")
      #expect(track == (ms == 45 ? 0 : 2 * width), "Track at \(ms) ms")
    }
  }

  private func check(_ frame: RGBA8Framebuffer, x: Int, y: Int, gray: Int) {
    let pixel = frame.pixel(x: x, y: y)
    #expect(abs(Int(pixel.r) - gray) <= 1, "Pixel at (\(x), \(y))")
    #expect(pixel.r == pixel.g && pixel.g == pixel.b)
  }

  @Test("Thumb caps stay pinned during stretch and the document sets compression")
  func stretch() throws {
    for (content, expected): (Double, Float) in [(670, 134), (1_280, 70), (100_000, 26)] {
      for offset in [-34, content - 320 + 34] {
        let geometry = try #require(
          ScrollCoordinator.barGeometry(
            containerRect: LayoutRect(width: 360, height: 320),
            contentSize: SIMD2(360, content), offset: SIMD2(0, offset), axis: .vertical,
            axisLock: .vertical, thumbWidth: 6, insets: .zero))
        let thumb = geometry.paintedThumb(axis: .vertical, scale: 2)
        #expect(thumb.height == expected)
        #expect(thumb.y == (offset < 0 ? 3 : 317 - expected))
      }
    }
  }

  @Test("Horizontal paint rounds up to device pixels and leaves drag travel continuous")
  func horizontal() throws {
    let bar = try #require(
      ScrollCoordinator.barGeometry(
        containerRect: LayoutRect(width: 360, height: 320),
        contentSize: SIMD2(1_440, 320), offset: SIMD2(320, 0), axis: .horizontal,
        axisLock: .horizontal, thumbWidth: 6, insets: .zero, expansion: 1))
    #expect(bar.hitRegion == LayoutRect(x: 0, y: 306, width: 360, height: 14))
    #expect(bar.track == LayoutRect(x: 3, y: 306, width: 354, height: 11))
    #expect(abs(bar.thumb.x - 81.66667) < 0.001)
    let painted = bar.paintedThumb(axis: .horizontal, scale: 2)
    #expect(painted == LayoutRect(x: 82, y: 306, width: 88.5, height: 11))
  }
}
