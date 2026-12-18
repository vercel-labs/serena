import SerenaCore
import SerenaRender
import Testing

@testable import SerenaRef

@Suite("Glass optics")
struct GlassOpticsTests {
  private func backdrop(
    sharp: SIMD4<Float>, soft: SIMD4<Float>
  ) -> PreparedEffectBackdrop {
    PreparedEffectBackdrop(
      origin: .zero, size: SIMD2(100, 40),
      backdrop: LinearFramebuffer(width: 1, height: 1, clear: sharp),
      blurred: LinearFramebuffer(width: 1, height: 1, clear: soft))
  }

  @Test("Materialization changes optical depth and the pointer lifts a local highlight")
  func materialize() {
    var glass = GPUEffectPayload(
      rect: SIMD4(0, 0, 100, 40), kind: .liquidGlass, phase: .backdrop, intensity: 0)
    let bg = backdrop(sharp: SIMD4(0, 0, 0, 1), soft: SIMD4(repeating: 1))
    func sample(_ x: Float) -> SIMD4<Float> {
      EffectEvaluator.evaluate(payload: glass, at: SIMD2(x, 20), backdrop: bg)
    }
    #expect(sample(20) == .zero)
    glass.timing.y = 0.5
    let partial = sample(20)
    glass.timing.y = 1
    let full = sample(20)
    #expect(partial.w == 1 && full.w == 1)
    #expect(partial.x > 0.4 && partial.x < 0.5 && full.x > 0.90)

    glass.header.z = GlassVisualStyle.clear.rawValue
    glass.params = SIMD4(14, 0, 0.2, 0.5)
    let hover = sample(20)
    #expect(hover.x > sample(80).x + 0.1)
    glass.timing.y = 1.35
    #expect(sample(20).x > hover.x)
  }

  @Test("A detailed backdrop deepens regular glass shadows while clear stays constant")
  func shadow() {
    var glass = GPUEffectPayload(
      rect: SIMD4(10, 5, 80, 30), kind: .liquidGlass, phase: .backdrop,
      shadowColor: SIMD4(0, 0, 0, 0.25), shadowParams: SIMD4(0, 2, 8, 0))
    func sample(sharp: SIMD4<Float>) -> Float {
      let bg = backdrop(sharp: sharp, soft: SIMD4(repeating: 1))
      return EffectEvaluator.evaluate(payload: glass, at: SIMD2(40, 38), backdrop: bg).w
    }
    let ink = SIMD4<Float>(0, 0, 0, 1)
    let paper = SIMD4<Float>(repeating: 1)
    #expect(sample(sharp: ink) > sample(sharp: paper))
    glass.header.z = GlassVisualStyle.clear.rawValue
    #expect(sample(sharp: ink) == sample(sharp: paper))
  }

  @Test("Chromatic dispersion, tint and rim highlights stay premultiplied on transparent edges")
  func alpha() {
    var image = LinearFramebuffer(width: 100, height: 40)
    for y in 0..<40 {
      for x in stride(from: 0, to: 100, by: 2) { image.setPixel(x: x, y: y, SIMD4(1, 0, 1, 1)) }
    }
    let bg = PreparedEffectBackdrop(
      origin: .zero, size: SIMD2(100, 40), backdrop: image,
      blurred: LinearFramebuffer(width: 1, height: 1, clear: SIMD4(0.5, 0, 0.5, 0.5)))
    for style in [GlassVisualStyle.regular, .clear, .tinted] {
      let glass = GPUEffectPayload(
        rect: SIMD4(5, 4, 90, 32), radii: SIMD4(repeating: 16),
        kind: .liquidGlass, phase: .backdrop, style: style.rawValue, opacity: 0.65,
        params: SIMD4(14, 0, 0.15, 0.5), color0: SIMD4(0.4, 0, 0.2, 0.4),
        color1: Color.white.simd, shadowColor: SIMD4(0, 0, 0, 0.28), shadowParams: SIMD4(0, 2, 8, 0)
      )
      for x in 0..<100 {
        let sample = EffectEvaluator.evaluate(
          payload: glass, at: SIMD2(Float(x) + 0.5, 12.5), backdrop: bg)
        #expect(sample.min() >= 0 && sample.max() == sample.w && sample.w <= 0.65)
      }
    }
  }

  @Test("A wide pane refracts farther than a small control at either pixel density")
  func widthAndScale() {
    var sharp = LinearFramebuffer(width: 120, height: 1, clear: SIMD4(0, 0, 0, 1))
    for x in 16...20 { sharp.setPixel(x: x, y: 0, SIMD4(repeating: 1)) }
    func sample(height: Float, scale: Float) -> Float {
      let size = SIMD2<Float>(120, height) * scale
      let bg = PreparedEffectBackdrop(
        origin: .zero, size: size, backdrop: sharp, blurred: sharp)
      let glass = GPUEffectPayload(
        rect: SIMD4(0, 0, size.x, size.y), kind: .liquidGlass, phase: .backdrop,
        style: GlassVisualStyle.clear.rawValue, params: SIMD4(14 * scale, 0, -1, -1))
      let point = SIMD2(14.5 * scale, size.y * 0.5)
      return EffectEvaluator.evaluate(payload: glass, at: point, backdrop: bg).y
    }
    #expect(sample(height: 36, scale: 1) < 0.01)
    let wide = sample(height: 120, scale: 1)
    #expect(wide > 0.8)
    #expect(abs(wide - sample(height: 120, scale: 2)) < 0.001)
  }

  @Test("An opaque offset shadow only covers the unoccupied fraction of the rim")
  func shadowCoverage() {
    let glass = GPUEffectPayload(
      rect: SIMD4(10, 5, 80, 30), kind: .liquidGlass, phase: .backdrop,
      shadowColor: SIMD4(0, 0, 0, 1), shadowParams: SIMD4(0, 6, 1, 0))
    let bg = backdrop(sharp: SIMD4(0, 0, 0, 1), soft: SIMD4(repeating: 1))
    let edge = EffectEvaluator.evaluate(payload: glass, at: SIMD2(40, 35), backdrop: bg)
    #expect(edge.w == 1)
  }

  @Test("Per-member suppression avoids swelling and leaves ordinary metaballs unchanged")
  func morphSmoothing() {
    let rect = SIMD4<Float>(32, 24, 64, 48)
    let members = (0..<8).flatMap { _ in [rect, SIMD4<Float>(repeating: 24), Color.white.simd] }
    func distance(_ loss: Float, kind: EffectKind = .liquidGlass) -> Float {
      let payload = GPUEffectPayload(
        rect: rect, kind: kind, params: SIMD4(14, 32, -1, -1),
        bars0: SIMD4(0, 1, 1, 1), bars1: SIMD4(1, 1, 1, loss))
      return GlassOptics.surface(point: SIMD2(64, 24), payload: payload, values: members.span).0
    }
    #expect(distance(1) == 0)
    #expect(distance(0.5) == -4)
    #expect(distance(0) == -8)
    #expect(distance(-1) == -8)
    #expect(distance(.nan) == -8)
    #expect(distance(2) == 0)
    #expect(distance(1, kind: .metaball) == distance(0, kind: .metaball))
  }
}
