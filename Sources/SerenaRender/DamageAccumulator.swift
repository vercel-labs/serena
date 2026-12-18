/// Merge nearby dirty bounds as they arrive. More than 32 disjoint clusters collapse to
/// a single bounding box, keeping storage and the final pairwise search bounded.
struct DamageAccumulator: ~Copyable {
  private let width: Int
  private let height: Int
  private var clusters: InlineArray<32, PixelRect> = .init(
    repeating: PixelRect(x0: 0, y0: 0, x1: 0, y1: 0))
  private var count = 0
  private var collapsed: PixelRect?

  init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }

  mutating func insert(_ raw: PixelRect) {
    guard !raw.isEmpty else { return }
    // Clamp before applying bleed so even unbounded input cannot overflow.
    let pad = DamagePlanner.bleedPadding
    var candidate = PixelRect(
      x0: max(raw.x0, pad) - pad, y0: max(raw.y0, pad) - pad,
      x1: min(raw.x1, width - pad) + pad, y1: min(raw.y1, height - pad) + pad
    )
    guard !candidate.isEmpty else { return }
    if let collapsed {
      self.collapsed = collapsed.union(candidate)
      return
    }

    var index = 0
    while index < count {
      if Self.areNear(clusters[index], candidate) {
        candidate = candidate.union(clusters[index])
        remove(at: index)
        index = 0
      } else {
        index += 1
      }
    }
    if count == clusters.count {
      for i in 0..<count { candidate = candidate.union(clusters[i]) }
      collapsed = candidate
      return
    }
    clusters[count] = candidate
    count += 1
  }

  mutating func finish() -> [PixelRect] {
    if let collapsed { return [collapsed] }
    while count > DamagePlanner.maxRects { mergeClosestPair() }
    var result: [PixelRect] = []
    result.reserveCapacity(count)
    for index in 0..<count { result.append(clusters[index]) }
    return result
  }

  private mutating func remove(at index: Int) {
    count -= 1
    for i in index..<count { clusters[i] = clusters[i + 1] }
  }

  private static func areNear(_ a: PixelRect, _ b: PixelRect) -> Bool {
    let gap = DamagePlanner.mergeProximity
    return a.x0 - gap <= b.x1 && b.x0 - gap <= a.x1
      && a.y0 - gap <= b.y1 && b.y0 - gap <= a.y1
  }

  private mutating func mergeClosestPair() {
    var bestI = 0
    var bestJ = 1
    var bestWaste = Int128.max
    for i in 0..<count {
      let a = clusters[i]
      let areaA = a.area
      for j in (i + 1)..<count {
        let b = clusters[j]
        let waste = a.union(b).area - areaA - b.area
        if waste < bestWaste {
          bestWaste = waste
          bestI = i
          bestJ = j
        }
      }
    }
    clusters[bestI] = clusters[bestI].union(clusters[bestJ])
    remove(at: bestJ)
  }
}

extension PixelRect {
  /// The accumulator clips coordinates to nonnegative Int values before computing area.
  fileprivate var area: Int128 { Int128(width) * Int128(height) }

  func union(_ other: PixelRect) -> PixelRect {
    if isEmpty { return other }
    if other.isEmpty { return self }
    return PixelRect(
      x0: min(x0, other.x0), y0: min(y0, other.y0),
      x1: max(x1, other.x1), y1: max(y1, other.y1))
  }
}
