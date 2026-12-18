package import SerenaLayout

/// Selectable graphemes in document order. A visual line can contain multiple directions
/// or more word starts than the native byte-sized indices can address.
package struct SemanticTextLayout: Sendable, Equatable {
  package struct Run: Sendable, Equatable {
    package let start: Int
    package let continuesLine: Bool
    package let rightToLeft: Bool
    package fileprivate(set) var bounds: LayoutRect
    package fileprivate(set) var lengths: [UInt8] = []
    package fileprivate(set) var wordStarts: [UInt8] = []
    package fileprivate(set) var positions: [Float] = []
    package fileprivate(set) var widths: [Float] = []
    package fileprivate(set) var value = ""
    package fileprivate(set) var endsParagraph = false

    package var end: Int { start + value.utf8.count }

    mutating func appendBounds(_ rect: LayoutRect) {
      let left = min(bounds.x, rect.x)
      let right = max(bounds.x + bounds.width, rect.x + rect.width)
      bounds.x = left
      bounds.width = right - left
      positions.append(rect.x)
      widths.append(rect.width)
    }

    mutating func finish(fallback: LayoutRect) {
      guard bounds.width.isFinite, positions.count == lengths.count else {
        bounds = fallback
        positions = []
        widths = []
        return
      }
      for i in positions.indices {
        let offset = positions[i] - bounds.x
        positions[i] = rightToLeft ? max(0, bounds.width - offset - widths[i]) : max(0, offset)
      }
    }
  }

  /// Matches the editor's word and punctuation runs, with trailing spaces owned by the word.
  private enum Category {
    case newline, space, word, punctuation

    init(_ ch: Character) {
      if ch.isNewline {
        self = .newline
      } else if ch.isWhitespace {
        self = .space
      } else if ch.isLetter || ch.isNumber || ch == "_" {
        self = .word
      } else {
        self = .punctuation
      }
    }

    func startsWord(after previous: Self) -> Bool {
      previous == .newline || (self != .space && self != .newline && self != previous)
    }
  }

  package let source: String
  package let head: Int?
  package let upstream: Bool
  package private(set) var runs: [Run]

  /// One committed leaf can contain many visual lines. A block separator belongs to the
  /// preceding leaf, so the ordered start offsets are sufficient to locate every run.
  package struct Leaf: Equatable, Sendable {
    package let id: SemanticNodeID
    let start: Int
    package let origin: SIMD2<Float>

    package init(id: SemanticNodeID, start: Int, origin: SIMD2<Float>) {
      self.id = id
      self.start = start
      self.origin = origin
    }
  }

  package var leaves: [Leaf] = []

  /// A layout is valid only for the measured UTF-8 sequence. Swift string equality
  /// also accepts reordered combining marks, even when the byte counts agree.
  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.head == rhs.head && lhs.upstream == rhs.upstream
      && lhs.source.utf8.elementsEqual(rhs.source.utf8)
      && lhs.runs == rhs.runs && lhs.leaves == rhs.leaves
  }

  /// Map the immutable commit's run geometry into one presented frame. A translation
  /// only changes bounds. The character arrays are run-relative and can remain shared.
  package mutating func present(
    _ transform: (SemanticNodeID, LayoutRect) -> LayoutRect
  ) {
    guard !leaves.isEmpty else { return }
    var index = 0
    for i in runs.indices {
      while index + 1 < leaves.count && leaves[index + 1].start <= runs[i].start {
        index += 1
      }
      let initial = runs[i].bounds
      let resolved = transform(leaves[index].id, initial)
      guard resolved != initial, Self.valid(resolved) else { continue }
      runs[i].bounds = resolved
      guard initial.width > 0, resolved.width != initial.width else { continue }
      let scale = resolved.width / initial.width
      guard scale.isFinite else {
        runs[i].widths = []
        runs[i].positions = []
        continue
      }
      for j in runs[i].positions.indices {
        runs[i].positions[j] = min(resolved.width, runs[i].positions[j] * scale)
        runs[i].widths[j] = min(resolved.width, runs[i].widths[j] * scale)
      }
    }
  }

  /// Measure each source range once, in ascending UTF-8 order. The final empty range after
  /// a hard break (or in an empty editor) represents an insertion point on its own line.
  package init?(
    source: String, fallbackBounds: LayoutRect, head: Int? = nil, upstream: Bool = false,
    measure: (Range<Int>, Bool) -> (bounds: LayoutRect, rightToLeft: Bool)? = { _, _ in nil }
  ) {
    self.source = source
    self.head = head
    self.upstream = upstream
    let fallback = Self.valid(fallbackBounds) ? fallbackBounds : .zero
    var runs: [Run] = []
    var previous = Category.newline
    var offset = 0
    var run = Run(start: 0, continuesLine: false, rightToLeft: false, bounds: fallback)
    for character in source {
      // An individual grapheme longer than the ABI's byte limit has no lossless encoding.
      // Keep the field's accessible value and omit the invalid text provider.
      guard let length = UInt8(exactly: character.utf8.count) else { return nil }
      let end = offset + Int(length)
      let category = Category(character)
      let measured = measure(offset..<end, category == .newline)
      let rect = measured?.bounds
      let bounds = rect.flatMap { Self.valid($0) ? $0 : nil }
      let rtl = measured?.rightToLeft ?? false
      let startsLine = previous == .newline || bounds.map { $0.y != run.bounds.y } == true
      if startsLine || rtl != run.rightToLeft || run.lengths.count > Int(UInt8.max) {
        if !run.lengths.isEmpty {
          run.finish(fallback: fallback)
          runs.append(run)
        }
        run = Run(
          start: offset, continuesLine: !startsLine, rightToLeft: rtl, bounds: bounds ?? fallback)
      }
      if category.startsWord(after: previous) {
        run.wordStarts.append(UInt8(run.lengths.count))
      }
      if let bounds { run.appendBounds(bounds) }
      run.value.append(character)
      run.lengths.append(length)
      run.endsParagraph = category == .newline
      previous = category
      offset = end
    }
    if !run.lengths.isEmpty {
      run.finish(fallback: fallback)
      runs.append(run)
    }
    if previous == .newline {
      let caret = measure(offset..<offset, false)?.bounds
      let bounds = caret.flatMap { Self.valid($0) ? $0 : nil } ?? fallback
      runs.append(Run(start: offset, continuesLine: false, rightToLeft: false, bounds: bounds))
    }
    self.runs = runs
  }

  private static func valid(_ rect: LayoutRect) -> Bool {
    rect.x.isFinite && rect.y.isFinite && rect.width >= 0 && rect.height >= 0
      && (rect.x + rect.width).isFinite && (rect.y + rect.height).isFinite
  }
}
