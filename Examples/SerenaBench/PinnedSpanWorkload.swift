private import SerenaCore
private import SerenaRender

/// Exercise specialized, mixed and general draws on every allocation-audited tick.
internal struct PinnedSpanWorkload {
  private let records: [GPUInstance]

  init() {
    let rect = SIMD4<Float>(0, 0, 20, 20)
    let box = GPUInstance.roundedRect(rect: rect, fill: .white)
    let image = GPUInstance.image(rect: rect, uv: rect, pageIndex: 0)
    let shadow = GPUInstance.shadow(rect: rect, color: .black, sigma: 4)
    records =
      Array(repeating: box, count: 8) + Array(repeating: image, count: 8)
      + Array(repeating: shadow, count: 8)
  }

  func encode() -> UInt64 {
    var draws = 0
    var pinned = 0
    let spans: InlineArray<3, Range<Int>> = [0..<8, records.indices, 7..<17]
    for i in spans.indices {
      PinnedSpanPlanner.forEachDraw(instances: records.span, range: spans[i]) { range, kind in
        draws += 1
        if kind != nil { pinned += range.count }
      }
    }
    precondition(draws == 5 && pinned == 24)
    return UInt64(pinned)
  }
}
