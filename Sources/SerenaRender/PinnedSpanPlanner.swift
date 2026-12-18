/// Selects kind-pinned fragment pipelines for homogeneous stretches of a main-frame draw.
package enum PinnedSpanPlanner {
  /// Decodes the `PrimitiveKind` discriminant stored in `instance.params.y`.
  package static func decodeKind(_ instance: GPUInstance) -> PrimitiveKind? {
    let raw = instance.params.y
    guard raw.isFinite && raw >= 0.0 && raw <= 255.0 else { return nil }
    let rounded = Int((raw + 0.5).rounded(.down))
    guard abs(raw - Float(rounded)) < 1e-4 else { return nil }
    return PrimitiveKind(rawValue: UInt8(rounded))
  }

  private static func pinnedKind(_ kind: PrimitiveKind?) -> PrimitiveKind? {
    switch kind {
    case .rect, .shadow, .glyph: kind
    default: nil
    }
  }

  /// Emits contiguous, nonempty draws in paint order. A nil kind selects the general shader.
  /// A single run always qualifies. Multiple runs must average at least eight instances each,
  /// with a hard limit of 64. Count every kind change, even between two general shader runs.
  package static func forEachDraw<E: Error>(
    instances: Span<GPUInstance>,
    range: Range<Int>,
    pinnedAvailable: Bool = true,
    isMainFrameTarget: Bool = true,
    isLCDDualSource: Bool = false,
    _ draw: (Range<Int>, PrimitiveKind?) throws(E) -> Void
  ) throws(E) {
    let bounds = range.clamped(to: instances.indices)
    guard !bounds.isEmpty else { return }
    guard pinnedAvailable && isMainFrameTarget && !isLCDDualSource else {
      return try draw(bounds, nil)
    }

    var previous = decodeKind(instances[bounds.lowerBound])
    var pinned = pinnedKind(previous)
    if bounds.count == 1 { return try draw(bounds, pinned) }

    // A late change can force a single general draw. Save only pipeline boundaries until
    // the entire span qualifies, so no draw needs to be undone or encoded twice.
    var boundaries = InlineArray<64, (end: Int, kind: PrimitiveKind?)>(repeating: (0, nil))
    let budget = min(boundaries.count, max(1, bounds.count / 8))
    var runs = 1
    var count = 0
    for index in bounds.dropFirst() {
      let kind = decodeKind(instances[index])
      if kind == previous { continue }
      guard runs < budget else { return try draw(bounds, nil) }
      runs += 1
      previous = kind

      let next = pinnedKind(kind)
      if next == pinned { continue }
      boundaries[count] = (index, pinned)
      count += 1
      pinned = next
    }

    var start = bounds.lowerBound
    for index in 0..<count {
      let boundary = boundaries[index]
      try draw(start..<boundary.end, boundary.kind)
      start = boundary.end
    }
    try draw(start..<bounds.upperBound, pinned)
  }
}
