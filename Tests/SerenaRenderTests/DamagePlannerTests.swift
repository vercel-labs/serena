import SerenaCore
import SerenaRender
import Testing

@Suite("Incremental damage planning")
struct DamagePlannerTests {
  private let viewport = SIMD2<Float>(512, 256)

  private func box(_ x: Float) -> GPUInstance {
    .roundedRect(rect: SIMD4(x, 20, 10, 10), fill: .white)
  }

  @Test("Layer boundaries can change the opacity of unchanged draw records")
  func layerBoundaries() {
    func check(_ a: [GPUInstance], _ b: [GPUInstance]) {
      var planner = DamagePlanner()
      _ = planner.plan(viewport: viewport, instances: a.span)
      for scene in [b, a] {
        let draw = planner.plan(viewport: viewport, instances: scene.span)
        #expect(draw == .whole(reason: .layerStructureChanged))
        #expect(planner.plan(viewport: viewport, instances: scene.span).isNoOpSkip)
      }
    }
    let begin = GPUInstance.layerBegin(opacity: 0.5)
    let end = GPUInstance.layerEnd()
    let group = [begin, box(20), box(800), box(120), end]
    // The marker and offscreen box have empty bounds. The visible boxes keep their indices.
    check([begin, box(20), end, box(120), box(800)], group)
    check([begin, box(20), end, box(120)], group)
    check([box(800), box(20), begin, box(120), end], group)
    check(
      [begin, box(20), end, begin, box(120), end], [begin, box(20), begin, end, box(120), end])
  }

  @Test("Balanced layer suffixes damage only their visible bounds", arguments: [false, true])
  func layerSuffix(hasPrefix: Bool) {
    let prefix: [GPUInstance] = hasPrefix ? [.layerBegin(), box(20), .layerEnd()] : []
    func check(_ suffix: [GPUInstance], _ expected: KeptDraw) {
      var planner = DamagePlanner()
      let baseline: Span<GPUInstance> = prefix.isEmpty ? .init() : prefix.span
      _ = planner.plan(viewport: viewport, instances: baseline)
      for scene in [prefix + suffix, prefix] {
        let records: Span<GPUInstance> = scene.isEmpty ? .init() : scene.span
        let draw = planner.plan(viewport: viewport, instances: records)
        #expect(draw == expected)
        #expect(planner.plan(viewport: viewport, instances: records).isNoOpSkip)
      }
    }

    let begin = GPUInstance.layerBegin(opacity: 0.5)
    let end = GPUInstance.layerEnd()
    let hidden = GPUInstance.roundedRect(rect: SIMD4(800, 0, 256, 256), fill: .white)
    let visible = PixelRect(x0: 117, y0: 17, x1: 133, y1: 33)
    check([begin, end], .partial([]))
    check([.layerBegin(rect: hidden.rect), hidden, end], .partial([]))
    check([begin, box(120), end], .partial([visible]))
    let depth = 256
    let nested =
      Array(repeating: begin, count: depth) + [box(120)]
      + Array(repeating: end, count: depth)
    check(nested + [box(220)], .partial([visible, PixelRect(x0: 217, y0: 17, x1: 233, y1: 33)]))
  }

  @Test("Packed cache signatures compare by bits and changing a layer damages its children")
  func packedKeys() {
    func layer(_ signature: UInt64) -> [GPUInstance] {
      [
        .layerBegin(
          rect: SIMD4(10, 20, 20, 10), clip: SIMD4(15, 0, 125, 80),
          cacheKey: LayerCacheKey(nodeID: 11, signature: signature)),
        .layerBegin(), box(120), .layerEnd(), .layerEnd(),
      ]
    }
    var planner = DamagePlanner()
    let base = layer(0)
    #expect(planner.plan(viewport: viewport, instances: base.span) == .whole(reason: .firstFrame))
    for signature: UInt64 in [0x8000_0000, 0x7FC0_0001, 0x7FC0_0002] {
      let frame = layer(signature)
      let draw = planner.plan(viewport: viewport, instances: frame.span)
      #expect(draw == .partial([PixelRect(x0: 12, y0: 17, x1: 128, y1: 33)]))
      #expect(planner.plan(viewport: viewport, instances: frame.span).isNoOpSkip)
    }
  }

  @Test(
    "An offscreen destination-in mask clears its parent, even inside a changed layer",
    arguments: [false, true])
  func maskMembership(changeParent: Bool) {
    let viewport = SIMD2<Float>(64, 32)
    let outer = GPUInstance.layerBegin(rect: SIMD4(0, 0, 64, 32), opacity: 0.5)
    let left = GPUInstance.roundedRect(rect: SIMD4(4, 4, 16, 16), fill: .white)
    let hidden = GPUInstance.roundedRect(rect: SIMD4(128, 4, 16, 16), fill: .white)
    let inner = GPUInstance.layerBegin(rect: hidden.rect)
    let normal = [outer, left, inner, hidden, .layerEnd(), .layerEnd()]
    var masked = normal
    masked[2] = .layerBegin(rect: hidden.rect, blendMode: .destinationIn)
    if changeParent { masked[0].fill.w = 0.75 }

    var planner = DamagePlanner()
    _ = planner.plan(viewport: viewport, instances: normal.span)
    for scene in [masked, normal] {
      let draw = planner.plan(viewport: viewport, instances: scene.span)
      #expect(draw == .whole(reason: .layerStructureChanged))
      #expect(planner.plan(viewport: viewport, instances: scene.span).isNoOpSkip)
    }
  }

  @Test("Nested edits retain both child footprints, advance the baseline and stop at the scope end")
  func nestedChanges() {
    func scene(opacity: Float, child: Float, sibling: Float) -> [GPUInstance] {
      let depth = 256
      var records = Array(repeating: GPUInstance.layerBegin(opacity: opacity), count: depth)
      records[0].clip = SIMD4(0, 0, 50, 50)
      records.append(box(child))
      records += Array(repeating: .layerEnd(), count: depth)
      records.append(box(sibling))
      return records
    }
    let first = scene(opacity: 1, child: 20, sibling: 320)
    let second = scene(opacity: 0.9, child: 120, sibling: 420)
    var planner = DamagePlanner()
    _ = planner.plan(viewport: viewport, instances: first.span)
    let draw = planner.plan(viewport: viewport, instances: second.span)
    let expected = [20, 120, 320, 420].map { PixelRect(x0: $0 - 3, y0: 17, x1: $0 + 13, y1: 33) }
    #expect(draw == .partial(expected))
    #expect(planner.plan(viewport: viewport, instances: second.span).isNoOpSkip)
  }

  @Test("Sparse updates, insertions and removals advance the baseline across block boundaries")
  func changingRecords() {
    var planner = DamagePlanner()
    _ = planner.plan(viewport: viewport, instances: Span())
    var scene = [GPUInstance](repeating: box(20), count: 97)
    let left = PixelRect(x0: 17, y0: 17, x1: 33, y1: 33)
    let right = PixelRect(x0: 117, y0: 17, x1: 133, y1: 33)
    #expect(planner.plan(viewport: viewport, instances: scene.span) == .partial([left]))
    scene[31].fill.y = 0
    scene[32].fill.y = 0
    scene[96] = box(120)
    scene.append(box(800))
    #expect(planner.plan(viewport: viewport, instances: scene.span) == .partial([left, right]))
    #expect(planner.plan(viewport: viewport, instances: scene.span).isNoOpSkip)
    scene.removeLast(2)
    #expect(planner.plan(viewport: viewport, instances: scene.span) == .partial([right]))
    #expect(planner.plan(viewport: viewport, instances: Span()) == .partial([left]))
    #expect(planner.plan(viewport: viewport, instances: Span()).isNoOpSkip)
  }

  @Test("An identical hazardous frame and its removal both require a whole draw")
  func hazards() {
    let effect = [GPUInstance.effectSlot(rect: SIMD4(0, 0, 64, 64))]
    let unmatched = [GPUInstance.layerBegin()]
    var planner = DamagePlanner()
    _ = planner.plan(viewport: viewport, instances: Span())
    for _ in 0..<2 {
      let draw = planner.plan(viewport: viewport, instances: effect.span)
      #expect(draw == .whole(reason: .effectSlotPresent))
    }
    let unbalanced = planner.plan(viewport: viewport, instances: unmatched.span)
    #expect(unbalanced == .whole(reason: .unbalancedLayers))
    #expect(planner.plan(viewport: viewport, instances: Span()) == unbalanced)
    #expect(planner.plan(viewport: viewport, instances: Span()).isNoOpSkip)
    planner.invalidate()
    #expect(
      planner.plan(viewport: viewport, instances: effect.span) == .whole(reason: .invalidated))
    #expect(
      planner.plan(viewport: viewport, instances: Span()) == .whole(reason: .effectSlotPresent))
  }

  @Test("Bleed and proximity merge transitively, keeping disjoint clusters in insertion order")
  func transitiveMerge() {
    let raw = [0, 28, 55, 14].map { PixelRect(x0: $0, y0: 0, x1: $0 + 2, y1: 2) }
    let result = DamagePlanner.coalesce(rects: raw, viewportWidth: 100, viewportHeight: 100)
    #expect(
      result == [PixelRect(x0: 53, y0: 0, x1: 59, y1: 4), PixelRect(x0: 0, y0: 0, x1: 32, y1: 4)])
  }

  @Test("Disjoint cluster overflow includes every subsequent bound")
  func clusterOverflow() {
    var raw = (0..<32).map { PixelRect(x0: $0 * 24, y0: 0, x1: $0 * 24 + 1, y1: 1) }
    let atCapacity = DamagePlanner.coalesce(rects: raw, viewportWidth: 900, viewportHeight: 300)
    #expect(atCapacity.count == DamagePlanner.maxRects)
    for rect in raw {
      #expect(atCapacity.contains { $0.intersected(with: rect) == rect })
    }
    raw.append(PixelRect(x0: 800, y0: 20, x1: 820, y1: 40))
    raw.append(PixelRect(x0: 855, y0: 200, x1: 860, y1: 315))
    let overflow = DamagePlanner.coalesce(rects: raw, viewportWidth: 900, viewportHeight: 300)
    #expect(overflow == [PixelRect(x0: 0, y0: 0, x1: 862, y1: 300)])
  }

  @Test("Bleed, proximity and merge costs handle the full Int range")
  func extremeCoordinates() {
    let full = PixelRect(x0: .min, y0: .min, x1: .max, y1: .max)
    let clipped = DamagePlanner.coalesce(rects: [full], viewportWidth: .max, viewportHeight: .max)
    #expect(clipped == [PixelRect(x0: 0, y0: 0, x1: .max, y1: .max)])
    let far = Int.max - 10
    let raw = [
      PixelRect(x0: 0, y0: 0, x1: 10, y1: 10),
      PixelRect(x0: 40, y0: 0, x1: 50, y1: 10),
      PixelRect(x0: far, y0: 0, x1: .max, y1: 10),
      PixelRect(x0: 0, y0: far, x1: 10, y1: .max),
      PixelRect(x0: far, y0: far, x1: .max, y1: .max),
    ]
    let merged = DamagePlanner.coalesce(rects: raw, viewportWidth: .max, viewportHeight: .max)
    #expect(merged.count == 4)
    #expect(merged.first == PixelRect(x0: 0, y0: 0, x1: 52, y1: 12))
  }

  @Test("Culling keeps nested layer units whole, bridges sixteen slots and preserves order")
  func cullLayerUnits() {
    var scene: [GPUInstance] = [.layerBegin(), .layerBegin(), box(20), .layerEnd(), .layerEnd()]
    scene += Array(repeating: box(220), count: 16)
    scene.append(box(20))
    scene += Array(repeating: box(220), count: 17)
    scene.append(box(20))
    let dirty = [
      PixelRect(x0: 31, y0: 20, x1: 35, y1: 30),
      PixelRect(x0: 219, y0: 20, x1: 225, y1: 30),
      PixelRect(x0: 32, y0: 20, x1: 45, y1: 30),
    ]
    let runs = DamagePlanner.cullInstances(instances: scene.span, to: dirty, viewport: viewport)
    #expect(runs == [[0..<22, 39..<40], [5..<39], []])
  }
}
