import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("Retained damage coverage")
struct DamageCoverageTests {
  @Test(
    "Replaying only the culled draws in each scissor matches a full frame",
    arguments: [UInt64(0x1234_ABCD), 0x88EC_FA23])
  func replay(seed: UInt64) throws {
    let globals = GlobalsUniform(viewport: SIMD2(32, 24))
    var full = SerenaRefBackend(width: 32, height: 24)
    var culled = SerenaRefBackend(width: 32, height: 24)
    var planner = DamagePlanner()
    var state = seed
    var frame = 0
    var sawSkip = false
    var sawSplit = false
    var sawNestedEdit = false
    for _ in 0..<10 {
      for (edit, scene) in edits(state: &state).enumerated() {
        frame += 1
        let records: Span<GPUInstance> = scene.isEmpty ? .init() : scene.span
        var retained = full.framebuffer
        full.submit(globals: globals, instances: records)
        let plan = planner.plan(viewport: globals.viewport, instances: records)
        guard case .partial(let rects) = plan else { continue }
        if rects.isEmpty { sawSkip = true }
        // Only the rectangle inside the inner layer changes on this step.
        if edit == 3, !rects.isEmpty, retained != full.framebuffer {
          sawNestedEdit = true
        }
        // A scissored clear and redraw replaces these pixels, leaving the rest untouched.
        try GPUFramePasses.renderDamage(
          instances: records, rects: rects, width: retained.width, height: retained.height
        ) { rect, ranges in
          if ranges.count > 1 { sawSplit = true }
          let draws = ranges.flatMap { scene[$0] }
          let input: Span<GPUInstance> = draws.isEmpty ? .init() : draws.span
          culled.submit(globals: globals, instances: input)
          for y in rect.y0..<rect.y1 {
            for x in rect.x0..<rect.x1 {
              retained.setPixel(x: x, y: y, culled.framebuffer.pixel(x: x, y: y))
            }
          }
        }
        if retained != full.framebuffer {
          Issue.record("Damage mismatch at seed \(seed), frame \(frame), scissors \(rects)")
          return
        }
      }
    }
    #expect(sawSkip && sawSplit, "Seed \(seed) must exercise skipped and split draws")
    #expect(sawNestedEdit, "Seed \(seed) must partially redraw a visible nested edit")
  }

  private func edits(state: inout UInt64) -> [[GPUInstance]] {
    func random(_ limit: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 32) % UInt64(limit))
    }
    func box() -> GPUInstance {
      let x = Float(random(38) - 6) + Float(random(4)) / 4
      let rect = SIMD4(x, Float(random(28) - 4), Float(5 + random(12)), Float(5 + random(12)))
      return .roundedRect(rect: rect, radius: Float(random(3)), fill: random(2) == 0 ? .blue : .red)
    }
    func layer() -> GPUInstance {
      let clip = SIMD4<Float>(Float(random(10)), 0, Float(20 + random(12)), 24)
      return .layerBegin(
        opacity: Float(1 + random(4)) / 4,
        blendMode: [.normal, .plusLighter, .destinationOut][random(3)],
        isolated: true, clip: random(2) == 0 ? clip : GPUInstance.noClip)
    }
    let outer = layer()
    let inner = layer()
    let mask = GPUInstance.layerBegin(blendMode: .destinationIn)
    let end = GPUInstance.layerEnd()
    let first = box()
    let second = box()
    let third = box()
    let group = [outer, first, inner, second, end, third, end]
    let hidden = GPUInstance.roundedRect(rect: SIMD4(64, 0, 8, 8), fill: .white)
    // Two overlapping draws separated by an offscreen run across a diff block boundary.
    let visible = GPUInstance.roundedRect(rect: SIMD4(4, 4, 12, 12), fill: .red)
    let overlapping = GPUInstance.roundedRect(rect: SIMD4(10, 4, 12, 12), fill: .blue)
    let sparse = [visible] + Array(repeating: hidden, count: 31)
    return [
      group, group + [layer(), hidden, end], group,
      [outer, first, inner, box(), end, third, end],
      [outer, first, mask, second, end, third, end],
      [layer(), first, mask, box(), end, third, end],
      [outer, first, mask, second, third, end, end], group,
      group + [layer(), box(), end], group,
      sparse + [visible], sparse + [overlapping], [], [],
    ]
  }
}
