import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@Suite("Clipped container borders")
struct BorderClipTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Opaque content leaves a continuous rounded stroke", arguments: [1, 2])
  func roundedBorder(scale: Int) async throws {
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(border: .all(1), width: .points(40), height: .points(40)),
      visual: NodeVisual(
        background: .black, borderColor: .white, borderWidth: 1,
        cornerRadii: SIMD4(repeating: 10), clipToBounds: true
      ),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(38), height: .points(38)),
          visual: NodeVisual(
            background: Color(red: 0, green: 0, blue: 1, alpha: 1), clipToBounds: true
          )
        )
      ]
    )
    let frames = try await MediaTestHelpers.renderOnGPUAndRef(
      root: root, width: 40, height: 40, scale: Float(scale), clearColor: .black
    )
    for frame in [frames.ref, frames.gpu] {
      // Sample the stroke near 45° in each corner. Its one-pixel width at 1× shares
      // coverage with the neighboring pixels. At 2× this sample is inside the stroke.
      let diagonal = 3 * scale
      let mirrored = frame.width - 1 - diagonal
      for x in [diagonal, mirrored] {
        for y in [diagonal, mirrored] {
          #expect(frame.pixel(x: x, y: y).g > (scale == 1 ? 100 : 230))
        }
      }
      #expect(frame.pixel(x: 0, y: frame.height / 2).g == 255)
      #expect(frame.pixel(x: 0, y: 0).g == 0)
      MediaTestHelpers.expectDominantBlue(frame.pixel(x: 4 * scale, y: 4 * scale - 1))
    }
  }

  @Test("Border inset applies to clipped hits before and after paint", arguments: [true, false])
  func borderHits(clipped: Bool) async throws {
    let session = await AppSession.start(width: 40, height: 40, clearColor: .black)
    let pipeline = await session.pipeline
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(border: .all(2), width: .points(40), height: .points(40)),
      visual: NodeVisual(borderColor: .white, borderWidth: 2, clipToBounds: clipped),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(36), height: .points(36)),
          visual: NodeVisual(background: .black, transform: .init(offset: SIMD2(-2, 0)))
        )
      ]
    )
    await session.commit(root: root, viewport: SIMD2(40, 40), at: 0)
    #expect(await pipeline.pick(at: SIMD2(1, 20)).nodeID == (clipped ? 1 : 2))
    #expect(await pipeline.pick(at: SIMD2(3, 20)).nodeID == 2)
    _ = try await pipeline.renderFrame(at: 0)
    #expect(await pipeline.pick(at: SIMD2(1, 20)).nodeID == (clipped ? 1 : 2))
    #expect(await pipeline.pick(at: SIMD2(3, 20)).nodeID == 2)
  }

  @Test("Both scroll tracks paint and hit inside the border once", arguments: [false, true])
  func scrollIndicators(virtual: Bool) async throws {
    let session = await AppSession.start(width: 100, height: 100, clearColor: .black)
    let pipeline = await session.pipeline
    var root = NodeDescriptor(
      id: 1,
      style: CompactStyle(border: .all(10), width: .points(100), height: .points(100)),
      visual: NodeVisual(background: .black, borderColor: .white, borderWidth: 10),
      scrollEnabled: true, scrollContentSizeOverride: virtual ? SIMD2(400, 400) : nil,
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(400), height: .points(400), flexShrink: 0)
        )
      ]
    )
    if virtual { root.scrollContentInsets = .all(10) }
    root.scrollIndicatorStyle = ScrollIndicatorStyle(
      indicatorInsets: virtual ? .all(4) : .zero
    ).resolving(isDark: true)
    await session.commit(root: root, viewport: SIMD2(100, 100), at: 0)
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(40, 40))
    _ = try await pipeline.renderFrame(at: 0.01)
    _ = try await pipeline.renderFrame(at: 0.10)
    let frame = await pipeline.framebuffer()
    let side = virtual ? 80 : 84
    #expect(frame.pixel(x: side, y: 24).r > 0)
    #expect(frame.pixel(x: 24, y: side).r > 0)
    func overIndicator(_ point: SIMD2<Float>) async -> Bool {
      let hits = await pipeline.pick(at: point).hits
      return await pipeline.updateIndicatorHover(hits: hits, at: point, timestamp: 0.11).target == 1
    }
    #expect(await overIndicator(SIMD2(Float(side), 24)))
    #expect(await overIndicator(SIMD2(24, Float(side))))
    #expect(await !overIndicator(SIMD2(94, 24)))
    #expect(await !overIndicator(SIMD2(24, 94)))
  }
}
